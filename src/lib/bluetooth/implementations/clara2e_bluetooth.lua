---
--- Clara 2E-specific Bluetooth implementation.
--- Uses BlueZ like the Libra 2, but a cold start has to load the Wi-Fi driver
--- first (see NxpPower), so enabling runs in a subprocess.

local DbusAdapter = require("src/lib/bluetooth/dbus_adapter")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local KoboBluetooth = require("src/kobo_bluetooth")
local Libra2Bluetooth = require("src/lib/bluetooth/implementations/libra2_bluetooth")
local NetworkMgr = require("ui/network/manager")
local NxpPower = require("src/lib/bluetooth/nxp_power")
local Subprocess = require("src/lib/bluetooth/subprocess")
local UIManager = require("ui/uimanager")
local WmtPower = require("src/lib/bluetooth/wmt_power")
local _ = require("gettext")
local ffiutil = require("ffi/util")
local logger = require("logger")

local Clara2EBluetooth = Libra2Bluetooth:extend({})

--- Polls for the adapter after starting the subprocess: 150 s in total, longer
--- than everything the subprocess waits for taken together (old daemons 5 s,
--- old hci0 6 s, firmware 10 s, hciattach 20 s, hci0 on D-Bus 5 s, D-Bus
--- reply 25 s, plus the pauses in between; after a takeover the adapter is
--- turned off and brought up a second time). A subprocess still running after
--- the wait would work against the Wi-Fi release and against the next attempt.
--- A subprocess that fails ends the wait early (see ENABLE_RESULT_FILE).
Clara2EBluetooth.BLUETOOTH_ENABLE_POLL_MILLISECONDS = 250
Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS = 600

--- Written by the enable subprocess when it is done: the attempt's token and
--- "ok" or "failed". The subprocess is double-forked, so it cannot be waited
--- for; without this a failed enable would be reported only after the whole
--- wait, and every Enable chosen meanwhile would be ignored.
Clara2EBluetooth.ENABLE_RESULT_FILE = "/tmp/kobo.koplugin-clara2e-enable-result"

--- Tells the attempts of one KOReader run apart in ENABLE_RESULT_FILE.
local attempt_counter = 0

--- Set when unloading the Wi-Fi driver the plugin loaded failed; the next
--- enable tries again. Kept on the class, like KoboBluetooth.wifi_borrowed,
--- because the plugin can be closed and initialised again meanwhile.
Clara2EBluetooth.wifi_release_failed = false

---
--- Records the outcome of the enable subprocess. Runs in the subprocess; the
--- file is renamed into place so that it is never read half-written.
--- @param token string The attempt's token
--- @param ok boolean Whether the adapter was brought up
function Clara2EBluetooth._writeEnableResult(token, ok)
    local path = Clara2EBluetooth.ENABLE_RESULT_FILE
    local file = io.open(path .. ".tmp", "w")

    if not file then
        return
    end

    file:write(token, " ", ok and "ok" or "failed", "\n")
    file:close()
    os.rename(path .. ".tmp", path)
end

---
--- Reads the outcome the enable subprocess of the given attempt recorded.
--- @param token string The attempt's token
--- @return string|nil "ok" or "failed", or nil while the subprocess runs
function Clara2EBluetooth._readEnableResult(token)
    local file = io.open(Clara2EBluetooth.ENABLE_RESULT_FILE, "r")

    if not file then
        return nil
    end

    local content = file:read("*a") or ""
    file:close()

    local recorded_token, result = content:match("^(%S+) (%a+)")

    -- Left by an earlier attempt whose subprocess outlived it
    if recorded_token ~= token then
        return nil
    end

    return result
end

---
--- Clara 2E devices are supported.
--- @return boolean True for Kobo Clara 2E devices
function Clara2EBluetooth:isDeviceSupported()
    return Device:isKobo() and Device.model == "Kobo_goldfinch"
end

---
--- Clara 2E-specific Bluetooth power-on logic.
--- Runs in a subprocess; the outcome is reported by _restoreWifiState once the
--- adapter is up or the wait is over. If KOReader is bringing Wi-Fi up itself,
--- waits for that, so that the driver is not loaded twice at the same time.
--- @param is_resume boolean True if called from resume context, false for manual turn-on
--- @param on_complete function Optional callback executed after Bluetooth enables
function Clara2EBluetooth:turnBluetoothOn(is_resume, on_complete)
    if is_resume == nil then
        is_resume = false
    end

    if not self:isDeviceSupported() then
        logger.warn("Clara2EBluetooth: Device not supported, cannot turn Bluetooth ON")

        UIManager:show(InfoMessage:new({
            text = _("Bluetooth not supported on this device"),
            timeout = 3,
        }))

        return
    end

    if self:isBluetoothEnabled() then
        logger.warn("Clara2EBluetooth: turn on Bluetooth was called while already on.")

        return
    end

    if self.enable_in_progress then
        local attempt = self.enable_attempt

        -- Asked for again after a Disable while the subprocess runs: just keep the attempt
        attempt.cancelled = false

        if on_complete then
            -- A connection asked for meanwhile is made once the adapter is up
            logger.info("Clara2EBluetooth: Bluetooth enable already in progress, callback kept for it")
            table.insert(attempt.callbacks, on_complete)
        else
            logger.warn("Clara2EBluetooth: Bluetooth enable already in progress, ignoring")
        end

        return
    end

    logger.info("Clara2EBluetooth: Turning Bluetooth ON (is_resume:", is_resume, ")")

    attempt_counter = attempt_counter + 1

    local attempt = {
        callbacks = { on_complete },
        cancelled = false,
        prevented_standby = false,
        started = false,
        token = os.time() .. "-" .. attempt_counter,
    }
    self.enable_in_progress = true
    self.enable_attempt = attempt

    -- The driver a failed release left behind is still the plugin's to unload
    if Clara2EBluetooth.wifi_release_failed then
        self:_releaseWifi()
    end

    -- A marker left by a KOReader that was killed meanwhile says nothing about Wi-Fi now
    NxpPower.clearWifiLoadedForBluetooth()
    Clara2EBluetooth.wifi_release_failed = false

    -- Still prevented after a turn-off that failed half-way; the calls are counted
    if not self.bluetooth_standby_prevented then
        UIManager:preventStandby()
        self.bluetooth_standby_prevented = true
        attempt.prevented_standby = true
    end

    UIManager:show(InfoMessage:new({
        text = _("Enabling Bluetooth…"),
        timeout = 2,
    }))

    local initial_wifi_was_on = NetworkMgr:isWifiOn()
    local wait_for_wifi = not initial_wifi_was_on and self:_isWifiBeingRestored(is_resume)

    if not initial_wifi_was_on and not wait_for_wifi then
        KoboBluetooth.setWifiBorrowed(true)
    end

    -- The callbacks may need Bluetooth and turn it on again: not after it was lost
    local function complete()
        if not self:isBluetoothEnabled() then
            return
        end

        for _, callback in ipairs(attempt.callbacks) do
            callback()
        end
    end

    -- Identifies the polls of this attempt (see _pollForBluetoothEnabledAndRestoreWifi)
    attempt.complete = complete

    local function enable()
        -- Disabled while queued or while waiting for Wi-Fi, or replaced by a newer attempt
        if self.enable_attempt ~= attempt then
            logger.dbg("Clara2EBluetooth: enable was cancelled before it started")

            return
        end

        attempt.started = true

        -- The Wi-Fi that was waited for may not have come up: the driver is loaded here then
        if not NetworkMgr:isWifiOn() then
            KoboBluetooth.setWifiBorrowed(true)
        end

        os.remove(Clara2EBluetooth.ENABLE_RESULT_FILE)

        local token = attempt.token

        ffiutil.runInSubProcess(function()
            Subprocess.detachFromStorage()
            Clara2EBluetooth._writeEnableResult(token, DbusAdapter.turnOn())
        end, false, true)

        self:_pollForBluetoothEnabledAndRestoreWifi(
            0,
            Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS,
            Clara2EBluetooth.BLUETOOTH_ENABLE_POLL_MILLISECONDS,
            is_resume,
            initial_wifi_was_on,
            complete
        )
    end

    UIManager:tickAfterNext(function()
        if not wait_for_wifi then
            enable()

            return
        end

        self:_waitForWifiThen(0, enable)
    end)
end

---
--- Forgets the enable attempt in progress; its polls stop at the next run.
function Clara2EBluetooth:_endEnableAttempt()
    self.enable_in_progress = false
    self.enable_attempt = nil
    os.remove(Clara2EBluetooth.ENABLE_RESULT_FILE)
end

---
--- Ends the polling of an attempt that is over: turnBluetoothOff cancelled it,
--- or a newer attempt replaced it. An attempt disabled while the subprocess was
--- running is turned off again as soon as the adapter is up.
--- See the base class for the parameters; the sixth is the attempt's callback.
function Clara2EBluetooth:_pollForBluetoothEnabledAndRestoreWifi(...)
    local attempt = self.enable_attempt

    if not self.enable_in_progress or not attempt or select(6, ...) ~= attempt.complete then
        logger.dbg("Clara2EBluetooth: enable was cancelled, polling stopped")

        return
    end

    if attempt.cancelled and self:isBluetoothEnabled() then
        logger.info("Clara2EBluetooth: Bluetooth came up after Disable was chosen, turning it off")
        self:_endEnableAttempt()
        Libra2Bluetooth.turnBluetoothOff(self, false)
        self:_releaseWifi()

        return
    end

    if
        attempt.started
        and Clara2EBluetooth._readEnableResult(attempt.token) == "failed"
        and not self:isBluetoothEnabled()
    then
        self:_failEnableAttempt(...)

        return
    end

    -- After a takeover the subprocess powers the adapter up, off and up again
    -- (see Clara2EAdapter.turnOn): the first "up" is not the end of the enable
    local poll_count, max_polls, poll_interval = ...

    if
        attempt.started
        and poll_count + 1 < max_polls
        and Clara2EBluetooth._readEnableResult(attempt.token) == nil
        and self:isBluetoothEnabled()
    then
        logger.dbg("Clara2EBluetooth: adapter is up but the enable subprocess still runs, waiting for it")

        local args = { ... }
        args[1] = poll_count + 1

        UIManager:scheduleIn(poll_interval / 1000, function()
            self:_pollForBluetoothEnabledAndRestoreWifi(unpack(args, 1, 6))
        end)

        return
    end

    Libra2Bluetooth._pollForBluetoothEnabledAndRestoreWifi(self, ...)
end

---
--- Ends an attempt whose subprocess failed, as a timed-out wait would.
--- See the base class's _pollForBluetoothEnabledAndRestoreWifi for the parameters.
function Clara2EBluetooth:_failEnableAttempt(_poll_count, _max_polls, _poll_interval, is_resume, initial_wifi_was_on)
    logger.warn("Clara2EBluetooth: The enable subprocess failed, not waiting for the adapter")

    if self.bluetooth_standby_prevented then
        UIManager:allowStandby()
        self.bluetooth_standby_prevented = false
    end

    self:_restoreWifiState(is_resume, initial_wifi_was_on, false)
end

---
--- Cancels an enable attempt before the adapter came up. If the subprocess has
--- not started yet, nothing is left to undo but the Wi-Fi and standby the
--- attempt took. A running subprocess cannot be stopped: the attempt is marked,
--- and the poll turns Bluetooth off once the adapter is up.
--- @param attempt table The attempt in progress
--- @param show_popup boolean Whether to show UI popup messages
function Clara2EBluetooth:_cancelEnable(attempt, show_popup)
    if attempt.started then
        logger.info("Clara2EBluetooth: Disable chosen while enabling, turning off once the adapter is up")
        attempt.cancelled = true
    else
        logger.info("Clara2EBluetooth: Disable chosen before the enable started, cancelling it")
        self:_endEnableAttempt()
        self:_releaseWifi()

        if attempt.prevented_standby and self.bluetooth_standby_prevented then
            UIManager:allowStandby()
            self.bluetooth_standby_prevented = false
        end
    end

    if show_popup ~= false then
        UIManager:show(InfoMessage:new({
            text = _("Bluetooth disabled"),
            timeout = 2,
        }))
    end
end

---
--- Turns Bluetooth off as on the Libra 2. An enable still in progress is
--- cancelled, whether the adapter is up already or not, so that it neither
--- blocks the next one nor reports a failure later.
--- @param show_popup boolean Whether to show UI popup messages
function Clara2EBluetooth:turnBluetoothOff(show_popup)
    if self.enable_in_progress and self:isDeviceSupported() and not self:isBluetoothEnabled() then
        self:_cancelEnable(self.enable_attempt, show_popup)

        return
    end

    Libra2Bluetooth.turnBluetoothOff(self, show_popup)

    -- Standby is prevented throughout an attempt: allowed means that it was turned off
    if self.enable_in_progress and not self.bluetooth_standby_prevented then
        self:_endEnableAttempt()
        self:_releaseWifi()
    end
end

---
--- Unloads the Wi-Fi driver if the plugin loaded it and nothing else has
--- started using Wi-Fi since. The marker is kept if unloading fails, and the
--- next enable tries again.
function Clara2EBluetooth:_releaseWifi()
    if NxpPower.wasWifiLoadedForBluetooth() then
        -- Not specific to MediaTek: looks at NetworkMgr and wpa_supplicant only
        local in_use, reason = WmtPower.isWifiInUse()

        if in_use then
            -- Whoever uses Wi-Fi now owns the driver
            logger.info("Clara2EBluetooth: leaving Wi-Fi on:", reason)
            NxpPower.clearWifiLoadedForBluetooth()
            Clara2EBluetooth.wifi_release_failed = false
        elseif NxpPower.releaseWifi() then
            NxpPower.clearWifiLoadedForBluetooth()
            Clara2EBluetooth.wifi_release_failed = false
        else
            logger.warn("Clara2EBluetooth: releasing Wi-Fi failed, the next enable tries again")
            Clara2EBluetooth.wifi_release_failed = true
        end
    end

    KoboBluetooth.setWifiBorrowed(false)
end

---
--- Ends an enable attempt: releases Wi-Fi and reports the outcome. If Bluetooth
--- does not survive the release, what the enable started is undone.
--- @param is_resume boolean Unused; kept for the base-class signature
--- @param initial_wifi_was_on boolean Unused; NxpPower remembers whether the plugin loaded the driver
--- @param is_enabled boolean True if the adapter came up, false if the wait timed out
function Clara2EBluetooth:_restoreWifiState(is_resume, initial_wifi_was_on, is_enabled) -- luacheck: ignore
    local cancelled = self.enable_attempt ~= nil and self.enable_attempt.cancelled

    self:_endEnableAttempt()
    self:_releaseWifi()

    if is_enabled and not self:isBluetoothEnabled() then
        logger.warn("Clara2EBluetooth: Bluetooth was lost while releasing Wi-Fi")
        is_enabled = false
        self:_cleanup(true)

        -- hciattach, bluetoothd and the chip power are still up
        if not DbusAdapter.turnOff() then
            -- As after a failed turn-off: the next enable starts over from there
            logger.warn("Clara2EBluetooth: Failed to stop the adapter, leaving standby prevented")
        elseif self.bluetooth_standby_prevented then
            UIManager:allowStandby()
            self.bluetooth_standby_prevented = false
        end
    end

    -- Disable was chosen while the subprocess ran, and the adapter never came up
    if cancelled and not is_enabled then
        logger.info("Clara2EBluetooth: cancelled enable is over")

        return
    end

    if not is_enabled then
        logger.warn("Clara2EBluetooth: Failed to turn ON")

        UIManager:show(InfoMessage:new({
            text = _("Failed to enable Bluetooth. Check device logs."),
            timeout = 3,
        }))

        return
    end

    logger.info("Clara2EBluetooth: Turned ON, standby prevented")

    UIManager:show(InfoMessage:new({
        text = _("Bluetooth enabled"),
        timeout = 2,
    }))

    self:emitBluetoothStateChangedEvent(true)
end

return Clara2EBluetooth
