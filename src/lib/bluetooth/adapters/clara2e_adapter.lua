---
--- Clara 2E-specific D-Bus adapter for Bluetooth control.
--- The Clara 2E runs the same BlueZ stack as the Libra 2, so everything that
--- only talks to BlueZ is inherited from Libra2Adapter. Its radio is an NXP
--- 88W8987 instead of a Realtek chip, so bringing the stack up and down differs.

local Libra2Adapter = require("src/lib/bluetooth/adapters/libra2_adapter")
local NxpPower = require("src/lib/bluetooth/nxp_power")
local Subprocess = require("src/lib/bluetooth/subprocess")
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
--- Powers the adapter off so that peers see a clean disconnect.
--- @field string
Clara2EAdapter.COMMAND_POWER_OFF = "dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 "
    .. "org.freedesktop.DBus.Properties.Set "
    .. "string:org.bluez.Adapter1 string:Powered variant:boolean:false"

---
--- Stops both daemons and waits for them to exit, so that the next start does
--- not race a dying bluetoothd for its D-Bus name.
--- @field string
Clara2EAdapter.COMMAND_STOP_DAEMONS = "killall bluetoothd 2>/dev/null; killall hciattach 2>/dev/null; "
    .. "i=0; while [ $i -lt 30 ] && (pgrep bluetoothd >/dev/null || pgrep hciattach >/dev/null); "
    .. "do sleep 0.1; i=$((i+1)); done; true"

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
--- Powers the chip, gets its firmware running and starts both daemons.
--- @return boolean True if the adapter was powered on
local function bringUp()
    local attached = NxpPower.isBluetoothPowered() and Subprocess.isProcessRunning(Clara2EAdapter.HCIATTACH_ARGV[1])

    if not attached then
        -- KOReader's launcher cuts the Bluetooth power, but leaves Nickel's hciattach behind
        os.execute(Clara2EAdapter.COMMAND_STOP_DAEMONS)

        -- A survivor keeps the old hci0, which would look powered as soon as the chip is
        if
            Subprocess.isProcessRunning(Clara2EAdapter.HCIATTACH_ARGV[1])
            or Subprocess.isProcessRunning(Libra2Adapter.BLUETOOTHD_ARGV[1])
        then
            logger.warn("Clara2EAdapter: The previous Bluetooth daemons did not exit")

            return false
        end

        if not NxpPower.loadFirmware() or not NxpPower.powerBluetoothOn() then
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

    return Libra2Adapter.executeCommands(Libra2Adapter.COMMANDS_ON)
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
--- the battery nor gets in the way of the next one. A Wi-Fi driver loaded here
--- is left for the caller to release (NxpPower.wasWifiLoadedForBluetooth).
--- @return boolean True if successful, false otherwise.
function Clara2EAdapter.turnOn()
    logger.info("Clara2EAdapter: Turning Bluetooth ON")

    if bringUp() then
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
