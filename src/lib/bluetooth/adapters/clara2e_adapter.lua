---
--- Clara 2E-specific D-Bus adapter for Bluetooth control.
--- The Clara 2E runs the same BlueZ stack as the Libra 2, so everything that
--- only talks to BlueZ is inherited from Libra2Adapter. Its radio is an NXP
--- 88W8987 instead of a Realtek chip, so bringing the stack up and down differs.

local Libra2Adapter = require("src/lib/bluetooth/adapters/libra2_adapter")
local NxpPower = require("src/lib/bluetooth/nxp_power")
local Subprocess = require("src/lib/bluetooth/subprocess")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Clara2EAdapter = setmetatable({}, { __index = Libra2Adapter })

---
--- Program and arguments to attach the HCI UART: what Nickel runs on this
--- device, without -n so that it returns once the UART is attached.
--- @field table
Clara2EAdapter.HCIATTACH_ARGV = {
    "/sbin/hciattach",
    "-t",
    "20",
    "ttymxc1",
    "any",
    "1500000",
    "flow",
}

---
--- Exists once the HCI UART is attached.
--- @field string
Clara2EAdapter.HCI_DEVICE = "/sys/class/bluetooth/hci0"

---
--- Lists the registered HCI adapters.
--- @field string
Clara2EAdapter.BLUETOOTH_CLASS_DIR = "/sys/class/bluetooth"

---
--- How long to wait for an old hci0 to be unregistered: up to 3 s, twice.
--- @field number
Clara2EAdapter.STALE_ADAPTER_POLL_MICROSECONDS = 100000
Clara2EAdapter.STALE_ADAPTER_MAX_POLLS = 30

---
--- Pause between turning Bluetooth off and on again after taking over the
--- daemons of an earlier session (see Clara2EAdapter.turnOn).
--- @field number
Clara2EAdapter.TAKEOVER_CYCLE_PAUSE_MICROSECONDS = 2000000

---
--- Powers the adapter off so that peers see a clean disconnect.
--- @field string
Clara2EAdapter.COMMAND_POWER_OFF = "dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 "
    .. "org.freedesktop.DBus.Properties.Set "
    .. "string:org.bluez.Adapter1 string:Powered variant:boolean:false"

---
--- Shell command that signals both daemons and waits for them to exit.
--- @param signal string Signal option for killall
--- @param max_tenths number Wait limit, in tenths of a second
--- @return string
local function stopDaemonsCommand(signal, max_tenths)
    return string.format(
        "killall %s bluetoothd 2>/dev/null; killall %s hciattach 2>/dev/null; "
            .. "i=0; while [ $i -lt %d ] && (pgrep bluetoothd >/dev/null || pgrep hciattach >/dev/null); "
            .. "do sleep 0.1; i=$((i+1)); done; true",
        signal,
        signal,
        max_tenths
    )
end

---
--- Stops both daemons and waits up to 3 s for them to exit, so that the next
--- start does not race a dying bluetoothd for its D-Bus name.
--- @field string
Clara2EAdapter.COMMAND_STOP_DAEMONS = stopDaemonsCommand("-TERM", 30)

---
--- Stops daemons left behind by Nickel and waits up to 2 s for them to exit.
--- KOReader's launcher cuts the Bluetooth power first. With a remote connected
--- in Nickel, hciattach then handles SIGTERM but blocks in
--- tty_wait_until_sent, draining output the unpowered chip never accepts
--- (2026-12-17: still there after 12 s). The wait is interruptible, so
--- COMMAND_KILL_DAEMONS ends it at once; a longer wait here gains nothing.
--- @field string
Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS = stopDaemonsCommand("-TERM", 20)

---
--- Kills daemons that ignored COMMAND_STOP_OLD_DAEMONS, waiting up to 3 s.
--- @field string
Clara2EAdapter.COMMAND_KILL_DAEMONS = stopDaemonsCommand("-KILL", 30)

---
--- Checks if Bluetooth is currently enabled.
--- Looks at the radio first: asking D-Bus would start bluetoothd, and an hci0
--- that survived a power cut still reports itself as powered.
--- @return boolean True if Bluetooth is powered on, false otherwise.
function Clara2EAdapter.isEnabled()
    if not NxpPower.isBluetoothPowered() then
        return false
    end

    if not lfs.attributes(Clara2EAdapter.HCI_DEVICE, "mode") then
        return false
    end

    return Libra2Adapter.isEnabled()
end

---
--- Whether hciattach or bluetoothd is still running.
--- @return boolean
local function oldDaemonsRunning()
    return Subprocess.isProcessRunning(Clara2EAdapter.HCIATTACH_ARGV[1])
        or Subprocess.isProcessRunning(Libra2Adapter.BLUETOOTHD_ARGV[1])
end

---
--- Describes the hciattach and bluetoothd processes still running, for the log.
--- @return string
local function describeOldDaemons()
    local descriptions = {}

    for _, target in ipairs({ Clara2EAdapter.HCIATTACH_ARGV[1], Libra2Adapter.BLUETOOTHD_ARGV[1] }) do
        for _, description in ipairs(Subprocess.describeProcesses(target)) do
            table.insert(descriptions, description)
        end
    end

    return table.concat(descriptions, "; ")
end

---
--- Waits until no hci0 is registered.
--- @return boolean True if hci0 is gone
local function waitForAdapterGone()
    for _ = 1, Clara2EAdapter.STALE_ADAPTER_MAX_POLLS do
        if not lfs.attributes(Clara2EAdapter.HCI_DEVICE, "mode") then
            return true
        end

        ffiutil.usleep(Clara2EAdapter.STALE_ADAPTER_POLL_MICROSECONDS)
    end

    return not lfs.attributes(Clara2EAdapter.HCI_DEVICE, "mode")
end

---
--- Makes sure the hci0 of a killed hciattach is gone before a new one is
--- attached. The kernel unregisters it only after its exit, and a new adapter
--- attached meanwhile would become hci1 while BlueZ and the plugin keep using
--- the dying hci0 (2026-12-17: the remote was refused until Bluetooth was
--- turned off and on). Unregistering may wait for the unpowered chip, so the
--- Bluetooth power is cycled if it takes too long.
--- @return boolean True if no hci0 is left
local function releaseStaleAdapter()
    if waitForAdapterGone() then
        return true
    end

    logger.warn("Clara2EAdapter: The old hci0 is still registered, cycling the Bluetooth power")
    NxpPower.powerBluetoothOff()

    if not NxpPower.powerBluetoothOn() then
        return false
    end

    if waitForAdapterGone() then
        return true
    end

    logger.warn("Clara2EAdapter: The old hci0 did not go away")

    return false
end

---
--- Lists the registered HCI adapters, for the log.
--- @return string
local function describeAdapters()
    local names = {}
    local ok, iterator, state = pcall(lfs.dir, Clara2EAdapter.BLUETOOTH_CLASS_DIR)

    if ok then
        for entry in iterator, state do
            if entry ~= "." and entry ~= ".." then
                table.insert(names, entry)
            end
        end
    end

    table.sort(names)

    return #names > 0 and table.concat(names, " ") or "none"
end

---
--- Powers the chip, gets its firmware running and starts both daemons.
--- @return boolean True if the adapter was powered on
--- @return boolean True if daemons of an earlier session had to be stopped first
local function bringUp()
    local attached = NxpPower.isBluetoothPowered() and Subprocess.isProcessRunning(Clara2EAdapter.HCIATTACH_ARGV[1])
    local took_over = false

    if not attached then
        -- KOReader's launcher cuts the Bluetooth power, but leaves Nickel's hciattach behind
        took_over = oldDaemonsRunning()
        os.execute(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS)

        if oldDaemonsRunning() then
            logger.warn("Clara2EAdapter: The previous Bluetooth daemons ignored SIGTERM:", describeOldDaemons())
            os.execute(Clara2EAdapter.COMMAND_KILL_DAEMONS)
        end

        -- A survivor keeps the old hci0, which would look powered as soon as the chip is
        if oldDaemonsRunning() then
            logger.warn("Clara2EAdapter: The previous Bluetooth daemons did not exit:", describeOldDaemons())

            return false
        end

        if not NxpPower.loadFirmware() or not releaseStaleAdapter() or not NxpPower.powerBluetoothOn() then
            return false
        end

        if not Subprocess.runDetached(Clara2EAdapter.HCIATTACH_ARGV) then
            logger.warn("Clara2EAdapter: Failed to attach HCI UART")

            return false
        end
    end

    if not Subprocess.isProcessRunning(Libra2Adapter.BLUETOOTHD_ARGV[1]) then
        if not Subprocess.startDaemon(Libra2Adapter.BLUETOOTHD_ARGV) then
            logger.warn("Clara2EAdapter: Failed to start bluetoothd")

            return false
        end
    end

    return Libra2Adapter.executeCommands(Libra2Adapter.COMMANDS_ON), took_over
end

---
--- Stops the daemons and powers the Bluetooth function off.
--- @return boolean True if the Bluetooth function is off
local function tearDown()
    os.execute(Clara2EAdapter.COMMAND_STOP_DAEMONS)

    return NxpPower.powerBluetoothOff()
end

---
--- Turns Bluetooth on. Blocks for several seconds when the chip is cold: call
--- it from a subprocess. A failed attempt is undone, so that it neither drains
--- the battery nor gets in the way of the next one. After taking over the
--- daemons of an earlier session, Bluetooth is turned off and on once. A Wi-Fi driver loaded here
--- is left for the caller to release (NxpPower.wasWifiLoadedForBluetooth).
--- @return boolean True if successful, false otherwise.
function Clara2EAdapter.turnOn()
    logger.info("Clara2EAdapter: Turning Bluetooth ON")

    local ok, took_over = bringUp()

    -- After a takeover the adapter comes up, but the remote is refused with
    -- le-connection-abort-by-local until Bluetooth is turned off and on
    -- (2026-12-17, three times; the cause is not known). The second bring-up
    -- starts from a clean state and finds nothing to take over.
    if ok and took_over then
        logger.info("Clara2EAdapter: Took over an earlier session's daemons, turning Bluetooth off and on once")
        Clara2EAdapter.turnOff()
        ffiutil.usleep(Clara2EAdapter.TAKEOVER_CYCLE_PAUSE_MICROSECONDS)
        ok = bringUp()
    end

    if ok then
        logger.info("Clara2EAdapter: Bluetooth adapters:", describeAdapters())

        return true
    end

    logger.warn("Clara2EAdapter: Bring-up failed, undoing it")
    tearDown()

    return false
end

---
--- Turns Bluetooth off. The chip is powered down even if BlueZ does not respond.
--- @return boolean True if successful, false otherwise.
function Clara2EAdapter.turnOff()
    logger.info("Clara2EAdapter: Turning Bluetooth OFF")

    if not Libra2Adapter.executeCommands({ Clara2EAdapter.COMMAND_POWER_OFF }) then
        logger.warn("Clara2EAdapter: BlueZ did not power the adapter off, stopping it anyway")
    end

    return tearDown()
end

return Clara2EAdapter
