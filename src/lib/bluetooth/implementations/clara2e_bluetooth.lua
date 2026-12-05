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

--- Polls for the adapter after starting the subprocess: 80 s in total, longer
--- than everything the subprocess waits for taken together (old daemons 3 s,
--- firmware 10 s, hciattach 20 s, hci0 on D-Bus 5 s, D-Bus reply 25 s, plus the
--- pauses in between). A subprocess still running after the wait would work
--- against the Wi-Fi release and against the next attempt.
Clara2EBluetooth.BLUETOOTH_ENABLE_POLL_MILLISECONDS = 250
Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS = 320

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
        logger.warn("Clara2EBluetooth: Bluetooth enable already in progress, ignoring")

        return
    end

    logger.info("Clara2EBluetooth: Turning Bluetooth ON (is_resume:", is_resume, ")")

    self.enable_in_progress = true

    -- A marker left by a KOReader that was killed meanwhile says nothing about Wi-Fi now
    NxpPower.clearWifiLoadedForBluetooth()

    -- Still prevented after a turn-off that failed half-way; the calls are counted
    if not self.bluetooth_standby_prevented then
        UIManager:preventStandby()
        self.bluetooth_standby_prevented = true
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

    -- on_complete may need Bluetooth and turn it on again: not after it was lost
    local function complete()
        if on_complete and self:isBluetoothEnabled() then
            on_complete()
        end
    end

    local function enable()
        -- The Wi-Fi that was waited for may not have come up: the driver is loaded here then
        if not NetworkMgr:isWifiOn() then
            KoboBluetooth.setWifiBorrowed(true)
        end

        ffiutil.runInSubProcess(function()
            Subprocess.detachFromStorage()
            DbusAdapter.turnOn()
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
--- Ends the polling of an attempt that turnBluetoothOff has cancelled.
--- See the base class for the parameters.
function Clara2EBluetooth:_pollForBluetoothEnabledAndRestoreWifi(...)
    if not self.enable_in_progress then
        logger.dbg("Clara2EBluetooth: enable was cancelled, polling stopped")

        return
    end

    Libra2Bluetooth._pollForBluetoothEnabledAndRestoreWifi(self, ...)
end

---
--- Turns Bluetooth off as on the Libra 2. The adapter may be up already while
--- the enable is still being polled; that attempt is over then too, so that it
--- neither blocks the next one nor reports a failure later.
--- @param show_popup boolean Whether to show UI popup messages
function Clara2EBluetooth:turnBluetoothOff(show_popup)
    Libra2Bluetooth.turnBluetoothOff(self, show_popup)

    -- Standby is prevented throughout an attempt: allowed means that it was turned off
    if self.enable_in_progress and not self.bluetooth_standby_prevented then
        self.enable_in_progress = false
        self:_releaseWifi()
    end
end

---
--- Unloads the Wi-Fi driver if the plugin loaded it and nothing else has
--- started using Wi-Fi since.
function Clara2EBluetooth:_releaseWifi()
    if NxpPower.wasWifiLoadedForBluetooth() then
        NxpPower.clearWifiLoadedForBluetooth()

        -- Not specific to MediaTek: looks at NetworkMgr and wpa_supplicant only
        local in_use, reason = WmtPower.isWifiInUse()

        if in_use then
            logger.info("Clara2EBluetooth: leaving Wi-Fi on:", reason)
        else
            NxpPower.releaseWifi()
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
    self.enable_in_progress = false
    self:_releaseWifi()

    if is_enabled and not self:isBluetoothEnabled() then
        logger.warn("Clara2EBluetooth: Bluetooth was lost while releasing Wi-Fi")
        is_enabled = false
        self:_cleanup(true)

        if self.bluetooth_standby_prevented then
            UIManager:allowStandby()
            self.bluetooth_standby_prevented = false
        end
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
