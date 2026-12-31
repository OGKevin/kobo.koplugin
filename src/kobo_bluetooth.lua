---
--- Bluetooth control module for MTK-based Kobo devices.
--- Provides on/off toggle functionality, device scanning using D-Bus commands
--- and prevents standby mode when Bluetooth is active.
---
--- This is based on the investigation done in docs/dev/investigations/bluetooth/

local BluetoothKeyBindings = require("src/bluetooth_keybindings")
local ConfirmBox = require("ui/widget/confirmbox")
local DbusAdapter = require("src/lib/bluetooth/dbus_adapter")
local DbusMonitor = require("src/lib/bluetooth/dbus_monitor")
local Device = require("device")
local DeviceManager = require("src/lib/bluetooth/device_manager")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDeviceHandler = require("src/lib/bluetooth/input_device_handler")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local UiMenus = require("src/lib/bluetooth/ui_menus")
local _ = require("gettext")
local logger = require("logger")

---
--- D-Bus callback priority constants.
--- Lower priority values are executed first.
--- These priorities control the execution order of D-Bus event handlers.
local PRIORITY_CACHE_SYNC = 10
local PRIORITY_USER_ACTIONS = 50

local KoboBluetooth = InputContainer:extend({
    name = "kobo_bluetooth",
    bluetooth_standby_prevented = false,
    bluetooth_was_enabled_before_suspend = false,
    key_bindings = nil,
    settings = nil,
    device_manager = nil,
    input_handler = nil,
    plugin = nil,
    dispatcher_registered_devices = {},
    additional_footer_content_func = nil,
    ui = nil,
    auto_detection_poll_task = nil,
    auto_detection_poll_interval = 1,
    last_seen_rssi = {},
    is_startup_auto_connect = true,
    is_discovery_active = false,
    is_auto_detection_active = false,
    is_auto_connect_active = false,
    direct_connect_ticks = 0,
    direct_connect_attempts_left = 0,
    direct_connect_last_attempt_time = 0,
    direct_connect_discovery_pending = false,
    direct_connect_wait_over = false,
    startup_enable_handled = false,
    is_closed = false,
})

---
--- Seconds between two runs of the direct connect loop, which looks for the
--- input nodes of paired devices (see _startDirectConnect).
KoboBluetooth.DIRECT_CONNECT_TICK_SECONDS = 1

--- Seconds until the first run of the direct connect loop after auto-connect starts.
KoboBluetooth.DIRECT_CONNECT_FIRST_TICK_SECONDS = 0.2

--- Runs of the loop between two background connect attempts, and the time
--- discovery stays paused after one: a failed attempt occupies the Bluetooth
--- stack for about 15 seconds ("connection timeout" on MTK devices).
KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS = 16

--- Background connect attempts after Bluetooth comes on when a single device is
--- paired. With several paired devices only one attempt is made.
KoboBluetooth.DIRECT_CONNECT_MAX_ATTEMPTS = 2

--- Runs of the loop after which discovery starts when no background attempt
--- claimed the radio first (every paired device already has an input node).
KoboBluetooth.DIRECT_CONNECT_DISCOVERY_DELAY_TICKS = 4

---
--- KOReader exit codes after which koreader.sh starts KOReader again at once
--- (platform/kobo/koreader.sh: KO_RC_RESTART and KO_RC_USBMS). Bluetooth stays
--- on for these. Every other exit hands the device to Nickel or powers it off.
KoboBluetooth.EXIT_CODES_KEEPING_BLUETOOTH = { [85] = true, [86] = true }

---
--- Installs a hook on Device:exit, which reader.lua calls once UIManager has
--- stopped and before the KOReader process ends. Without it the daemons that
--- the plugin started keep running into Nickel: Nickel then sees Bluetooth as
--- off and cannot turn it on, and the next KOReader start finds the daemons
--- stuck (the launcher cuts the chip's power under them). Installed once per
--- KOReader run; the hook calls the singleton KoboBluetooth.
function KoboBluetooth:_installExitHook()
    if Device._kobo_bluetooth_original_exit then
        return
    end

    local original_exit = Device.exit
    Device._kobo_bluetooth_original_exit = original_exit

    Device.exit = function(device, ...)
        local ok, err = pcall(self.onKOReaderExit, self, UIManager._exit_code)

        if not ok then
            logger.warn("KoboBluetooth: Turning Bluetooth off on exit failed:", err)
        end

        if original_exit then
            return original_exit(device, ...)
        end
    end
end

---
--- Turns Bluetooth off when KOReader exits for good (to Nickel, a reboot or a
--- power-off), so that Nickel gets the chip in the state it expects. Bluetooth
--- stays on when KOReader restarts or enters USB mode, as KOReader comes back
--- straight after.
--- @param exit_code number|nil UIManager's exit code
function KoboBluetooth:onKOReaderExit(exit_code)
    if not self:isDeviceSupported() then
        return
    end

    if exit_code and KoboBluetooth.EXIT_CODES_KEEPING_BLUETOOTH[exit_code] then
        logger.info("KoboBluetooth: KOReader exits with code", exit_code, "and comes back, leaving Bluetooth as it is")

        return
    end

    if self:isBluetoothEnabled() then
        logger.info("KoboBluetooth: KOReader exits with code", exit_code, ", turning Bluetooth off")
        self:turnBluetoothOff(false)

        return
    end

    if self.enable_in_progress then
        logger.warn("KoboBluetooth: KOReader exits while Bluetooth is being enabled, it may stay on")
    end
end

---
--- Checks if Bluetooth control is supported on this device.
--- Base implementation returns false. Subclasses should override.
--- @return boolean True if device is supported, false otherwise.
function KoboBluetooth:isDeviceSupported()
    return false
end

---
--- Basic initialization required by the Widget framework.
--- This method is called automatically by Widget:new() before the plugin instance is available.
--- It is intentionally left empty because full initialization (with plugin access) happens in initWithPlugin().
function KoboBluetooth:init() end

---
--- Performs cleanup of all Bluetooth-related resources.
--- This includes stopping monitoring, closing input devices, and stopping polling.
--- Safe to call multiple times - includes nil guards for all resources.
--- @param broadcast_refresh boolean Whether to broadcast a UI refresh event (default: true)
function KoboBluetooth:_cleanup(broadcast_refresh)
    logger.dbg("KoboBluetooth: _cleanup")

    -- Stop key bindings polling
    if self.key_bindings then
        self.key_bindings:stopPolling()
    end

    -- Stop auto-detection and auto-connect
    self:stopAutoDetectionPolling(broadcast_refresh)
    self:stopAutoConnectPolling(broadcast_refresh)
    self:_cancelDeferredConnect()

    -- Stop DBus monitoring
    if self.dbus_monitor then
        self.dbus_monitor:stopMonitoring()
        self.dbus_monitor:unregisterCallback("kobobluetooth:on_disconnect")
    end

    -- Close all input devices
    if self.input_handler then
        self.input_handler:closeAllIsolatedInputDevices()
    end

    logger.dbg("KoboBluetooth: _cleanup completed")
end

---
--- Initializes Bluetooth control module with plugin instance.
--- Logs appropriate message based on device support.
--- @param plugin table Plugin instance with settings and saveSettings method
function KoboBluetooth:initWithPlugin(plugin)
    if not self:isDeviceSupported() then
        logger.warn("KoboBluetooth: Not on MTK Kobo device, Bluetooth control disabled")

        return
    end

    logger.info("KoboBluetooth: Initialized on MTK device")

    self:_installExitHook()
    self:_cleanup(false)

    self.is_closed = false

    self.ui = plugin.ui
    self.device_manager = DeviceManager:new()
    self.input_handler = InputDeviceHandler:new()
    self.dbus_monitor = DbusMonitor:new()
    self.plugin = plugin

    self.dispatcher_registered_devices = {}
    self.last_seen_rssi = {}
    self.is_auto_detection_active = false
    self.is_auto_connect_active = false

    self.device_manager:registerDeviceConnectCallback(function(device)
        self:onDeviceConnected(device)
    end)
    self.device_manager:registerDeviceDisconnectCallback(function(device)
        self:onDeviceDisconnected(device)
    end)

    self.input_handler:registerDeviceCloseCallback(function(device_address, device_path)
        self:onInputDeviceClosed(device_address, device_path)
    end)

    self.input_handler:registerDeviceOpenCallback(function(device_address)
        self:_rememberLastConnectedDevice(device_address)
    end)

    logger.dbg("KoboBluetooth: plugin:", plugin and "available" or "nil")
    logger.dbg("KoboBluetooth: plugin.settings:", plugin and plugin.settings and "available" or "nil")

    if plugin and plugin.settings then
        logger.info("KoboBluetooth: Creating key_bindings with settings")
        self.key_bindings = BluetoothKeyBindings:new({
            settings = plugin.settings,
        })
        self.key_bindings:setup(function()
            plugin:saveSettings()
        end, self.input_handler)
        logger.info("KoboBluetooth: key_bindings setup with input_handler")
    else
        logger.warn("KoboBluetooth: Cannot create key_bindings - plugin or settings not available")
    end

    self:setupFooterContentGenerator()

    if self:_enableBluetoothOnStartup() then
        return
    end

    if self:isBluetoothEnabled() and not self.bluetooth_standby_prevented then
        logger.dbg("KoboBluetooth: Bluetooth enabled on startup, preventing standby.")

        UIManager:preventStandby()
        self.bluetooth_standby_prevented = true
    end

    self:_startBluetoothProcesses()
    self.input_handler:autoOpenConnectedDevices(self.device_manager:getDevices())
    self:_runDeferredEnableCompletion()
end

---
--- Runs the completion callback of an enable that finished while the plugin
--- was closed (see _pollForBluetoothEnabledAndRestoreWifi), now that the
--- Bluetooth processes run again. A connection requested while Bluetooth was
--- off is made this way. The callback is discarded when Bluetooth is off again
--- by now: running it would turn Bluetooth back on.
function KoboBluetooth:_runDeferredEnableCompletion()
    local on_complete = self.enable_completion_deferred

    self.enable_completion_deferred = nil

    if not on_complete or not self:isBluetoothEnabled() then
        return
    end

    logger.dbg("KoboBluetooth: executing the on_complete callback of an enable that finished while closed")
    on_complete()
end

---
--- Turns Bluetooth on when "Enable on startup" is set, once per KOReader run.
--- The plugin keeps one KoboBluetooth object and calls initWithPlugin on it
--- again whenever KOReader switches between file manager and reader, so
--- startup_enable_handled records that the setting has acted. Nothing is done
--- when Bluetooth is already on. The enable is asynchronous and treated like a
--- resume: its completion starts the Bluetooth processes and opens the
--- connected devices, and KOReader's own Wi-Fi restore setting decides what
--- happens to Wi-Fi.
--- @return boolean True if an enable was started
function KoboBluetooth:_enableBluetoothOnStartup()
    if self.startup_enable_handled then
        return false
    end

    self.startup_enable_handled = true

    local settings = self.plugin and self.plugin.settings

    if not settings or not settings.enable_bluetooth_on_startup or self:isBluetoothEnabled() then
        return false
    end

    logger.info("KoboBluetooth: Enabling Bluetooth on startup")
    self:turnBluetoothOn(true)

    return true
end

---
--- Stores the device whose input node was opened last; the direct connect loop
--- contacts it first after Bluetooth comes on (see _makeDirectConnectAttempt).
--- @param device_address string Bluetooth device address
function KoboBluetooth:_rememberLastConnectedDevice(device_address)
    local settings = self.plugin and self.plugin.settings

    if not settings or settings.bluetooth_last_connected == device_address then
        return
    end

    settings.bluetooth_last_connected = device_address
    self.plugin:saveSettings()
end

---
--- Checks if Bluetooth is currently enabled.
--- @return boolean True if Bluetooth is powered on, false otherwise.
function KoboBluetooth:isBluetoothEnabled()
    if not self:isDeviceSupported() then
        return false
    end

    return DbusAdapter.isEnabled()
end

---
--- Gets paired devices from the device manager.
--- Filters all cached devices to return only paired ones.
--- @return table Array of paired device information
function KoboBluetooth:_getPairedDevices()
    local all_devices = self.device_manager:getDevices()
    local paired_devices = {}

    for _, device in ipairs(all_devices) do
        if device.paired then
            table.insert(paired_devices, device)
        end
    end

    return paired_devices
end

---
--- Checks if footer status display is enabled.
--- @return boolean True if footer status should be shown (defaults to true)
function KoboBluetooth:isFooterStatusEnabled()
    if not self.plugin or not self.plugin.settings then
        return true
    end

    local show_footer_status = self.plugin.settings.show_bluetooth_footer_status

    if show_footer_status == nil then
        return true
    end

    return show_footer_status
end

---
--- Checks if auto-detection is currently active.
--- @return boolean True if auto-detection is running and monitoring devices
function KoboBluetooth:isAutoDetectionActive()
    if not self:isBluetoothEnabled() then
        return false
    end

    if not self.plugin or not self.plugin.settings.enable_auto_detection_polling then
        return false
    end

    return self.is_auto_detection_active
end

---
--- Checks if auto-connect is currently active.
--- @return boolean True if auto-connect is running and monitoring devices
function KoboBluetooth:isAutoConnectActive()
    if not self:isBluetoothEnabled() then
        return false
    end

    if not self.plugin or not self.plugin.settings.enable_auto_connect_polling then
        return false
    end

    return self.is_auto_connect_active
end

---
--- Sets up the footer content generator function.
--- This creates a function that will be called by ReaderFooter to display Bluetooth status.
function KoboBluetooth:setupFooterContentGenerator()
    self.additional_footer_content_func = function()
        if not self:isDeviceSupported() then
            return ""
        end

        if not self:isFooterStatusEnabled() then
            return ""
        end

        if not self.ui or not self.ui.view or not self.ui.view.footer then
            return ""
        end

        local footer = self.ui.view.footer

        local function should_hide_when_disabled(footer_obj)
            return footer_obj
                and footer_obj.settings
                and footer_obj.settings.all_at_once
                and footer_obj.settings.hide_empty_generators
        end

        local is_enabled = self:isBluetoothEnabled()
        local is_auto_connect_active = self:isAutoConnectActive()
        local is_auto_detect_active = self:isAutoDetectionActive()
        local item_prefix = footer.settings and footer.settings.item_prefix or "icons"

        local bluetooth_symbol_on = ""
        local bluetooth_symbol_off = ""
        local bluetooth_letter = "BT"

        logger.dbg(
            "KoboBluetooth: Generating footer content - is_enabled:",
            is_enabled,
            "is_auto_connect_active:",
            is_auto_connect_active,
            "is_auto_detect_active:",
            is_auto_detect_active,
            "item_prefix:",
            item_prefix
        )

        if item_prefix == "icons" then
            if is_enabled then
                if is_auto_connect_active then
                    return bluetooth_symbol_on .. "\u{F06E}"
                end

                if is_auto_detect_active then
                    return bluetooth_symbol_on .. "\u{F0208}"
                end

                return bluetooth_symbol_on
            end

            if should_hide_when_disabled(footer) then
                return ""
            end

            return bluetooth_symbol_off
        end

        if item_prefix == "compact_items" then
            if is_enabled then
                if is_auto_connect_active then
                    return bluetooth_symbol_on .. "\u{F06E}"
                end

                if is_auto_detect_active then
                    return bluetooth_symbol_on .. "\u{F0208}"
                end

                return bluetooth_symbol_on
            end

            if should_hide_when_disabled(footer) then
                return ""
            end

            return bluetooth_symbol_off
        end

        if is_enabled then
            if is_auto_connect_active then
                return bluetooth_letter .. ": " .. _("On (Connect)")
            end

            if is_auto_detect_active then
                return bluetooth_letter .. ": " .. _("On (Detect)")
            end

            return bluetooth_letter .. ": " .. _("On")
        end

        if should_hide_when_disabled(footer) then
            return ""
        end

        return bluetooth_letter .. ": " .. _("Off")
    end
end

---
--- Adds Bluetooth status to the footer.
--- Should be called when the reader UI is available.
function KoboBluetooth:addAdditionalFooterContent(ui)
    if not self:isDeviceSupported() then
        return
    end

    if not ui or not ui.view or not ui.view.footer then
        logger.warn("KoboBluetooth: Cannot add footer content - UI not available")

        return
    end

    if self.additional_footer_content_func then
        ui.view.footer:addAdditionalFooterContent(self.additional_footer_content_func)
        logger.info("KoboBluetooth: Added Bluetooth status to footer")
    end
end

---
--- Removes Bluetooth status from the footer.
--- Should be called during cleanup.
function KoboBluetooth:removeAdditionalFooterContent(ui)
    if not self:isDeviceSupported() then
        return
    end

    if not ui or not ui.view or not ui.view.footer then
        return
    end

    if self.additional_footer_content_func then
        ui.view.footer:removeAdditionalFooterContent(self.additional_footer_content_func)
        logger.info("KoboBluetooth: Removed Bluetooth status from footer")
    end
end

---
--- Emits BluetoothStateChanged event.
--- @param state boolean True if Bluetooth is ON, false if OFF.
function KoboBluetooth:emitBluetoothStateChangedEvent(state)
    UIManager:sendEvent(Event:new("BluetoothStateChanged", { state = state }))
    UIManager:broadcastEvent(Event:new("RefreshAdditionalContent"))
end

---
--- Starts all Bluetooth-related processes after Bluetooth is confirmed enabled.
--- This includes device manager, D-Bus monitoring, auto-detection, and auto-connect.
--- This is shared logic used by both manual Bluetooth enable and post-resume polling.
function KoboBluetooth:_startBluetoothProcesses()
    if not self:isBluetoothEnabled() then
        return
    end

    self.device_manager:loadDevices()
    self:syncPairedDevicesToSettings()
    self:startAutoConnectPolling(true)
    self:startAutoDetectionPolling()

    self.dbus_monitor:registerCallback("kobobluetooth:device_manager_sync", function(device_address, properties)
        self.device_manager:updateDeviceProperties(device_address, properties)
    end, PRIORITY_CACHE_SYNC)

    -- Register disconnect handler to handle disconnect events
    -- when auto-detect is not active as when it is
    -- it will handle disconnect events
    self.dbus_monitor:registerCallback("kobobluetooth:on_disconnect", function(device_address, properties)
        if properties.Connected ~= nil and properties.Connected == false and not self:isAutoDetectionActive() then
            self:_handleDisconnection(device_address)
        end
    end, PRIORITY_USER_ACTIONS)

    self.dbus_monitor:startMonitoring()

    if self.key_bindings then
        self.key_bindings:startPolling()
    end
end

---
--- True while the plugin may power the Wi-Fi function of the shared radio chip
--- for Bluetooth (MTK devices and Clara 2E, from the start of an enable with Wi-Fi off
--- until the adapter is up and any power the plugin added is released).
--- Other plugins that want Wi-Fi can read it and wait for the
--- "BluetoothWifiReleased" event instead of racing the plugin.
KoboBluetooth.wifi_borrowed = false

---
--- Records whether the plugin currently holds the Wi-Fi function for
--- Bluetooth, and broadcasts BluetoothWifiReleased when it lets go.
--- @param borrowed boolean
function KoboBluetooth.setWifiBorrowed(borrowed)
    local was_borrowed = KoboBluetooth.wifi_borrowed
    KoboBluetooth.wifi_borrowed = borrowed

    if was_borrowed and not borrowed then
        logger.dbg("KoboBluetooth: Wi-Fi released, broadcasting BluetoothWifiReleased")
        UIManager:broadcastEvent(Event:new("BluetoothWifiReleased"))
    end
end

--- Polls before enabling Bluetooth, when KOReader is restoring Wi-Fi after a
--- wake-up: how often to check that Wi-Fi is up, and for how many checks.
KoboBluetooth.WIFI_RESTORE_POLL_SECONDS = 0.25
KoboBluetooth.WIFI_RESTORE_MAX_POLLS = 40

---
--- Whether KOReader itself is bringing Wi-Fi up right now, so the plugin must
--- neither power the chip nor turn anything off afterwards.
--- NetworkListener:onResume runs restoreWifiAsync() plus a connectivity check
--- when "auto restore Wi-Fi" is on; a pending connection means someone used
--- NetworkMgr:enableWifi() / turnOnWifi().
--- @param is_resume boolean True when called from the resume path
--- @return boolean
function KoboBluetooth:_isWifiBeingRestored(is_resume)
    if NetworkMgr.pending_connection or NetworkMgr.pending_connectivity_check then
        return true
    end

    return is_resume == true and NetworkMgr.wifi_was_on == true and G_reader_settings:isTrue("auto_restore_wifi")
end

---
--- Waits (polling) until KOReader's Wi-Fi restore has powered the chip, then
--- runs the callback. Gives up waiting after WIFI_RESTORE_MAX_POLLS and runs
--- it anyway: the restore may have failed, and Bluetooth can still come up.
--- @param poll_count number Polls done so far
--- @param callback function Run once Wi-Fi is up or the wait is over
function KoboBluetooth:_waitForWifiThen(poll_count, callback)
    if NetworkMgr:isWifiOn() then
        logger.dbg("KoboBluetooth: Wi-Fi is up after", poll_count, "polls")
        callback()

        return
    end

    if poll_count >= KoboBluetooth.WIFI_RESTORE_MAX_POLLS then
        logger.warn("KoboBluetooth: Wi-Fi did not come up, enabling Bluetooth anyway")
        callback()

        return
    end

    UIManager:scheduleIn(KoboBluetooth.WIFI_RESTORE_POLL_SECONDS, function()
        self:_waitForWifiThen(poll_count + 1, callback)
    end)
end

---
--- Whether the Bluetooth processes run already. initWithPlugin starts them when
--- it finds Bluetooth on, which can happen while the poll of an asynchronous
--- enable has not noticed yet that the adapter is up.
--- @return boolean
function KoboBluetooth:_hasBluetoothProcesses()
    return self.dbus_monitor ~= nil and self.dbus_monitor:isActive()
end

---
--- Hook run once an enable attempt is over (adapter powered, or timed out).
--- Device implementations that power the Wi-Fi chip for Bluetooth override it
--- to release the chip (see MTKBluetooth). Wi-Fi that was brought up through
--- KOReader's network manager is never turned off by the plugin: whoever
--- started it owns it.
--- @param is_resume boolean True if called from resume context, false for manual turn-on
--- @param initial_wifi_was_on boolean Whether WiFi was on before Bluetooth enable
--- @param is_enabled boolean True if the adapter came up, false if the wait timed out
function KoboBluetooth:_restoreWifiState(is_resume, initial_wifi_was_on, is_enabled)
    logger.dbg(
        "KoboBluetooth: nothing to restore for Wi-Fi",
        "is_resume:",
        is_resume,
        "initial_wifi_was_on:",
        initial_wifi_was_on,
        "is_enabled:",
        is_enabled
    )
end

---
--- Internal callback for polling Bluetooth enabled state.
--- Recursively schedules itself until Bluetooth is enabled or timeout is reached.
--- Handles WiFi restoration based on context (resume vs manual turn-on).
---
--- KOReader may close the plugin and initialise it again while the enable is
--- in progress (a book is opened or closed). Two cases follow from that. If
--- the plugin is closed when the adapter comes up, nothing is started and
--- on_complete is kept in enable_completion_deferred: the next initWithPlugin
--- finds Bluetooth on, starts the processes itself and then runs the callback
--- (_runDeferredEnableCompletion). If that initWithPlugin has already run and
--- started the processes, they are not started a second time.
--- @param poll_count number Current poll attempt number
--- @param max_polls number Maximum number of polling attempts
--- @param poll_interval number Milliseconds between poll attempts
--- @param is_resume boolean True if called from resume, false for manual turn-on
--- @param initial_wifi_was_on boolean Whether WiFi was on before Bluetooth enable
--- @param on_complete function Optional callback to execute after Bluetooth is enabled
function KoboBluetooth:_pollForBluetoothEnabledAndRestoreWifi(
    poll_count,
    max_polls,
    poll_interval,
    is_resume,
    initial_wifi_was_on,
    on_complete
)
    poll_count = poll_count + 1

    if not self:isBluetoothEnabled() then
        if poll_count >= max_polls then
            logger.warn("KoboBluetooth: Timeout waiting for Bluetooth to enable")

            if self.bluetooth_standby_prevented then
                logger.dbg("KoboBluetooth: Bluetooth enable failed, allowing standby")
                UIManager:allowStandby()
                self.bluetooth_standby_prevented = false
            end

            self:_restoreWifiState(is_resume, initial_wifi_was_on, false)

            return
        end

        logger.dbg("KoboBluetooth: scheduling bluetooth enabled check", poll_count)

        UIManager:scheduleIn(poll_interval / 1000, function()
            self:_pollForBluetoothEnabledAndRestoreWifi(
                poll_count,
                max_polls,
                poll_interval,
                is_resume,
                initial_wifi_was_on,
                on_complete
            )
        end)

        return
    end

    if self.is_closed then
        logger.info("KoboBluetooth: Bluetooth enabled while the plugin is closed, the next init starts the processes")
        self.enable_completion_deferred = on_complete
        self:_restoreWifiState(is_resume, initial_wifi_was_on, true)

        return
    end

    if self:_hasBluetoothProcesses() then
        logger.dbg("KoboBluetooth: Bluetooth enabled, processes already running")
    else
        logger.info("KoboBluetooth: Bluetooth enabled, starting processes")

        if not self.bluetooth_standby_prevented then
            logger.dbg("KoboBluetooth: preventing standby")
            UIManager:preventStandby()
            self.bluetooth_standby_prevented = true
        end

        self:_startBluetoothProcesses()
        self.input_handler:autoOpenConnectedDevices(self.device_manager:getDevices())
    end

    self:_restoreWifiState(is_resume, initial_wifi_was_on, true)

    if on_complete then
        logger.dbg("KoboBluetooth: executing on_complete callback")
        on_complete()
    end
end

---
--- Turns Bluetooth on asynchronously.
--- Handles WiFi state intelligently based on context.
--- Must be overridden by device-specific implementations.
--- @param is_resume boolean True if called from resume context (uses auto_restore_wifi setting),
---                   false for manual turn-on (always restores to original state). Defaults to false.
--- @param on_complete function Optional callback to execute after Bluetooth is enabled successfully.
---                     Called after Bluetooth processes are started and WiFi is restored.
--- @error Throws error if not overridden
function KoboBluetooth:turnBluetoothOn(is_resume, on_complete)
    error("KoboBluetooth:turnBluetoothOn(is_resume, on_complete) must be overridden by device-specific implementation")
end

---
--- Turns Bluetooth off via D-Bus commands and allows standby.
--- This is device-specific and must be overridden by subclasses.
--- @param show_popup boolean Whether to show UI popup messages
--- @error Throws error if not overridden
function KoboBluetooth:turnBluetoothOff(show_popup)
    error("KoboBluetooth:turnBluetoothOff() must be overridden by device-specific implementation")
end

---
--- Starts event-driven auto-detection for Bluetooth devices.
--- When enabled, registers a universal D-Bus callback to detect when any paired device connects.
--- Opens input handlers automatically when devices connect.
function KoboBluetooth:startAutoDetectionPolling()
    if not self.plugin or not self.plugin.settings.enable_auto_detection_polling then
        logger.dbg("KoboBluetooth: Auto-detection not enabled in settings")

        return
    end

    if not self.input_handler or not self.device_manager or not self.dbus_monitor then
        logger.warn("KoboBluetooth: Cannot start auto-detection - handlers not available")

        return
    end

    if self.plugin.settings.disable_auto_detection_after_connect then
        local devices = self.device_manager:getDevices()
        local has_connected_device = false

        for _, device in ipairs(devices) do
            if device.connected then
                has_connected_device = true
                break
            end
        end

        if has_connected_device then
            logger.dbg("KoboBluetooth: Skipping auto-detection - device already connected")

            return
        end
    end

    logger.info("KoboBluetooth: Starting auto-detection via D-Bus monitoring")

    -- Register a single universal callback for auto-detection
    self.dbus_monitor:registerCallback("kobobluetooth:auto_detection", function(device_address, properties)
        self:onAutoDetectionPropertyChanged(device_address, properties)
    end, PRIORITY_USER_ACTIONS)

    self.is_auto_detection_active = true

    UIManager:broadcastEvent(Event:new("RefreshAdditionalContent"))
end

---
--- Stops the auto-detection polling.
--- @param broadcast_refresh boolean Whether to broadcast a UI refresh event (default: true)
function KoboBluetooth:stopAutoDetectionPolling(broadcast_refresh)
    logger.dbg("KoboBluetooth: Stopping auto-detection")

    if broadcast_refresh == nil then
        broadcast_refresh = true
    end

    if self.is_auto_detection_active then
        self.dbus_monitor:unregisterCallback("kobobluetooth:auto_detection")
        self.is_auto_detection_active = false
        logger.dbg("KoboBluetooth: Unregistered auto-detection callback")
    end

    logger.dbg("KoboBluetooth: Stopped auto-detection")

    if broadcast_refresh then
        UIManager:broadcastEvent(Event:new("RefreshAdditionalContent"))
    end
end

---
--- Callback handler for auto-detection property changes.
--- Handles Connected property changes for any paired device.
--- Paired property changed to true is treated as a connection event.
--- @param device_address string Bluetooth device address
--- @param properties table Changed properties from D-Bus signal
function KoboBluetooth:onAutoDetectionPropertyChanged(device_address, properties)
    logger.dbg("KoboBluetooth: Auto-detection property changed for", device_address, ":", properties)

    if properties.Connected ~= nil then
        self:onConnectedPropertyChanged(device_address, properties.Connected)
    end

    if properties.Paired ~= nil then
        self:onConnectedPropertyChanged(device_address, properties.Paired)
    end
end

---
--- Callback handler for auto-connect property changes.
--- Handles RSSI property changes for any paired device.
--- Auto-connect only monitors RSSI to detect when devices come within range.
--- @param device_address string Bluetooth device address
--- @param properties table Changed properties from D-Bus signal
function KoboBluetooth:onAutoConnectPropertyChanged(device_address, properties)
    logger.dbg("KoboBluetooth: Auto-connect property changed for", device_address, ":", properties)

    if properties.RSSI ~= nil then
        self:onRssiPropertyChanged(device_address, properties)
    end
end

---
--- Handles device connection state change (connected or disconnected).
--- For disconnection: stores current RSSI to prevent immediate reconnection.
--- For connection: attempts to auto-open the input device.
--- @param device_address string Bluetooth device address
--- @param connected boolean True if device connected, false if disconnected
function KoboBluetooth:onConnectedPropertyChanged(device_address, connected)
    if connected == false then
        self:_handleDisconnection(device_address)
    elseif connected == true and (self.is_auto_detection_active or self.is_auto_connect_active) then
        self:_handleConnection(device_address)
    end
end

---
--- Handles device disconnection.
--- Stores current RSSI to prevent immediate reconnection.
--- Attempts to restart auto-connect and auto-detection polling after disconnect.
--- @param device_address string Bluetooth device address
function KoboBluetooth:_handleDisconnection(device_address)
    local device = self.device_manager:getDeviceByAddress(device_address)

    logger.dbg("KoboBluetooth: onDisconnect device", device)

    if not device then
        logger.dbg("KoboBluetooth: Device not found:", device_address)

        return
    end

    if device.rssi then
        logger.info("KoboBluetooth: Device", device_address, "disconnected with RSSI", device.rssi)
        self.last_seen_rssi[device_address] = device.rssi
    end

    logger.dbg("KoboBluetooth: restarting auto-connect and auto-detect polling after disconnect")

    self:startAutoConnectPolling()
    self:startAutoDetectionPolling()
end

---
--- Handles device connection.
--- Attempts to auto-open the input device when a device connects. A device whose
--- input node the direct connect loop opened already is left alone.
---
--- The input node may appear a moment after the Connected property, or not at
--- all. This handler runs on the UI thread, so it does not wait for the node:
--- the input handler opens the device once the node exists
--- (openIsolatedInputDeviceWhenPresent) and _onInputDeviceAutoOpened follows up.
--- @param device_address string Bluetooth device address
function KoboBluetooth:_handleConnection(device_address)
    local device = self.device_manager:getDeviceByAddress(device_address)

    if not device then
        logger.dbg("KoboBluetooth: Device not found:", device_address)

        return
    end

    if not device.connected then
        logger.dbg("KoboBluetooth: Device not connected:", device_address)

        return
    end

    if self:_hasOpenInputReader(device_address) then
        logger.dbg("KoboBluetooth: Input device already open for", device_address)

        return
    end

    logger.info("KoboBluetooth: Device", device_address, "connected")

    logger.info("KoboBluetooth: Auto-opening input device for", device.name or device.address)

    local show_notifications = self.plugin.settings.show_device_ready_notifications ~= false

    self.input_handler:openIsolatedInputDeviceWhenPresent(device, show_notifications, function(opened_device)
        self:_onInputDeviceAutoOpened(opened_device)
    end)
end

---
--- Follows up once the input device of a connected device has been opened
--- automatically. The last seen RSSI is forgotten, which resets the tracking
--- for the next disconnect and reconnect, key polling starts, and auto-detection
--- and auto-connect stop if their "after connection" settings say so.
--- @param device table Device information from the device manager
function KoboBluetooth:_onInputDeviceAutoOpened(device)
    logger.info("KoboBluetooth: Auto-opened input device for", device.name or device.address)

    self.last_seen_rssi[device.address] = nil

    if self.key_bindings then
        self.key_bindings:startPolling()
    end

    if self.plugin.settings.disable_auto_detection_after_connect then
        logger.info("KoboBluetooth: Stopping auto-detection after successful connection")
        self:stopAutoDetectionPolling(true)
    end

    if self.plugin.settings.disable_auto_connect_after_connect then
        logger.info("KoboBluetooth: Stopping auto-connect after successful connection")
        self:stopAutoConnectPolling(true)
    end
end

---
--- Handles changes to the RSSI property.
--- Attempts to auto-connect to a device when it comes within range.
--- Only triggers connection attempt if RSSI has changed from the last seen value
--- to avoid duplicate connection attempts from repeated D-Bus signals. A device
--- whose input reader is open is not connected a second time. While a background
--- connect attempt is in flight (to this device or to another one, the stack
--- handles one request at a time), no request is made and the reading is
--- forgotten, so the next one is acted on once the attempt is over.
---
--- The connection is requested in the background (_connectNearbyDevice): this
--- handler runs on the UI thread, and the request takes several seconds to return.
--- @param device_address string Bluetooth device address
--- @param properties table Changed properties from D-Bus signal
function KoboBluetooth:onRssiPropertyChanged(device_address, properties)
    logger.info("KoboBluetooth: Device", device_address, "RSSI changed to", properties.RSSI)

    local rssi = properties.RSSI

    if not rssi or rssi <= -127 or rssi == 0 then
        logger.dbg("KoboBluetooth: Device not nearby (RSSI:", rssi, ")")

        return
    end

    local last_rssi = self.last_seen_rssi[device_address]
    logger.dbg("KoboBluetooth: last RSSI for device", device_address, last_rssi)

    if last_rssi == rssi then
        logger.dbg("KoboBluetooth: RSSI unchanged for", device_address, "- skipping connection attempt")

        return
    end

    self.last_seen_rssi[device_address] = rssi

    local device = self.device_manager:getDeviceByAddress(device_address)

    if not device then
        logger.dbg("KoboBluetooth: Paired device not found for auto connecting:", device_address)

        return
    end

    if device.connected then
        logger.dbg("KoboBluetooth: Device already connected:", device_address)

        return
    end

    if not device.paired then
        logger.dbg("KoboBluetooth: Device not paired:", device_address)

        return
    end

    if self:_hasOpenInputReader(device_address) then
        logger.dbg("KoboBluetooth: Device already has an input reader:", device_address)

        return
    end

    if self:_pendingDirectConnectSeconds() > 0 then
        logger.dbg("KoboBluetooth: Background connect pending, not connecting", device_address, "on this reading")
        self.last_seen_rssi[device_address] = nil

        return
    end

    logger.info("KoboBluetooth: Auto-connecting to nearby paired device:", device.name or device.address)

    self.is_startup_auto_connect = false

    self:_connectNearbyDevice(device)
end

---
--- Asks the stack, in the background, to connect to a paired device that
--- discovery has just seen nearby.
---
--- The request (Device1.Connect) returns only when the connection is up or has
--- failed, which takes 6 to 11 seconds on MTK devices. Made on the UI thread it
--- freezes KOReader for that long, so it goes to a subprocess instead, like the
--- attempts of the direct connect loop. The result is not reported back: the
--- direct connect loop, which runs for as long as auto-connect is active, opens
--- the device's input node once it exists and shows the ready notification
--- (_onInputNodeDetected). A request that fails shows nothing; the device is
--- tried again on a later RSSI reading.
---
--- The attempt is recorded like one of the loop's, so that further readings and
--- a manual "Connect" leave the stack alone until it has had its time
--- (_pendingDirectConnectSeconds), and the loop makes no attempt of its own
--- meanwhile, unless initWithPlugin runs again and renews the loop's attempt
--- budget. When the subprocess cannot be started, the reading is forgotten
--- so the next one is acted on.
--- @param device table Device information from the device manager
--- @return boolean True if the background request was started
function KoboBluetooth:_connectNearbyDevice(device)
    if not self.device_manager:connectDeviceInBackground(device) then
        logger.warn("KoboBluetooth: Background connect to", device.address, "did not start")
        self.last_seen_rssi[device.address] = nil

        return false
    end

    self.direct_connect_attempts_left = 0
    self.direct_connect_last_attempt_time = os.time()

    return true
end

---
--- Whether an input reader is open for this device. The stack reports Connected
--- up to ten seconds after the link is up; an open reader is the reliable sign.
--- @param device_address string Bluetooth device address
--- @return boolean
function KoboBluetooth:_hasOpenInputReader(device_address)
    return self.input_handler ~= nil and self.input_handler:getIsolatedReader(device_address) ~= nil
end

---
--- Seconds the last background connect attempt may still occupy the stack
--- (a failed attempt takes about DIRECT_CONNECT_ATTEMPT_TICKS seconds). A
--- second request meanwhile fails with "in progress", whichever device it is for.
--- @return number Seconds left, zero or negative when no attempt is pending
function KoboBluetooth:_pendingDirectConnectSeconds()
    return KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS - (os.time() - self.direct_connect_last_attempt_time)
end

---
--- Stops the auto-connect polling and Bluetooth discovery.
--- @param broadcast_refresh boolean Whether to broadcast a UI refresh event (default: true)
function KoboBluetooth:stopAutoConnectPolling(broadcast_refresh)
    logger.dbg("KoboBluetooth: Stopping auto-connect")

    if broadcast_refresh == nil then
        broadcast_refresh = true
    end

    self:_stopDirectConnect()

    if self.is_auto_connect_active then
        self.dbus_monitor:unregisterCallback("kobobluetooth:auto_connect")
        self.is_auto_connect_active = false
        self.last_seen_rssi = {}
        logger.dbg("KoboBluetooth: Unregistered auto-connect callback")
    end

    if self.is_discovery_active then
        DbusAdapter.stopDiscovery()
        self.is_discovery_active = false
    end

    logger.dbg("KoboBluetooth: Stopped auto-connect")

    if broadcast_refresh then
        UIManager:broadcastEvent(Event:new("RefreshAdditionalContent"))
    end
end

---
--- Starts auto-connecting to nearby paired Bluetooth devices via D-Bus monitoring.
--- When enabled, starts discovery and monitors RSSI changes to detect nearby devices.
--- @param after_bluetooth_enabled boolean True when Bluetooth has just been turned on or
---   auto-connect has just been enabled: paired devices are then also contacted directly,
---   and discovery starts a few seconds later so it does not compete with those attempts.
function KoboBluetooth:startAutoConnectPolling(after_bluetooth_enabled)
    logger.dbg("KoboBluetooth: startAutoConnectPolling")

    if not self.plugin or not self.plugin.settings.enable_auto_connect_polling then
        logger.dbg("KoboBluetooth: Auto-connect not enabled in settings")

        return
    end

    if not self.device_manager or not self.dbus_monitor then
        logger.warn("KoboBluetooth: Cannot start auto-connect - handlers not available")

        return
    end

    if self.plugin.settings.disable_auto_connect_after_connect then
        local devices = self.device_manager:getDevices()

        for _, device in ipairs(devices) do
            if device.connected then
                logger.dbg("KoboBluetooth: Skipping auto-connect - device already connected")

                return
            end
        end
    end

    logger.info("KoboBluetooth: Starting auto-connect via D-Bus monitoring")

    -- Register a single universal callback for auto-connect
    self.dbus_monitor:registerCallback("kobobluetooth:auto_connect", function(device_address, properties)
        self:onAutoConnectPropertyChanged(device_address, properties)
    end, PRIORITY_USER_ACTIONS)

    if after_bluetooth_enabled and not self.is_discovery_active then
        self.direct_connect_discovery_pending = true
    elseif not self.is_discovery_active and not self.direct_connect_discovery_pending then
        local discovery_started = DbusAdapter.startDiscovery()

        if not discovery_started then
            logger.warn("KoboBluetooth: Failed to start discovery, not starting auto-connect")

            return
        end

        self.is_discovery_active = true
    end

    self.is_auto_connect_active = true

    self:_startDirectConnect(after_bluetooth_enabled)
end

---
--- Starts the direct connect loop that runs alongside discovery-based auto-connect.
---
--- Discovery only notices a paired device once an inquiry cycle happens to see it
--- (20 to 30 seconds), and the Connected property arrives up to ten seconds after
--- the link is up. The loop is quicker on both ends. Every
--- DIRECT_CONNECT_TICK_SECONDS it looks for the input nodes of the paired devices
--- and opens the ones that exist right away (_openPresentInputNodes), which also
--- catches connections the remote initiates. With with_attempts it also asks the
--- stack to connect to a paired device directly, in the background
--- (_makeDirectConnectAttempt), and holds discovery back until the attempts have
--- had their time (_startDelayedDiscovery, _resumeDiscoveryAfterAttempt).
--- Attempts are only made right after Bluetooth comes on, not after a device
--- disconnects: contacting a device that was just switched off only keeps the
--- stack busy.
---
--- Loop state on the instance: direct_connect_task (the scheduled function, nil
--- while stopped), direct_connect_ticks (runs so far), direct_connect_attempts_left,
--- direct_connect_last_attempt_tick and _time (the most recent background
--- attempt), direct_connect_discovery_pending (discovery still to be started)
--- and direct_connect_rearm_tick (the run on which discovery resumes after an
--- attempt).
---
--- Calling this while the loop runs keeps the running loop: with_attempts renews
--- its attempt budget, without it the remaining budget is dropped (after a
--- disconnect, the device that was just switched off must not be contacted).
--- @param with_attempts boolean Whether to make direct connection attempts
function KoboBluetooth:_startDirectConnect(with_attempts)
    if not self.input_handler or not self.device_manager then
        return
    end

    if with_attempts then
        self.direct_connect_attempts_left = KoboBluetooth.DIRECT_CONNECT_MAX_ATTEMPTS
        self.direct_connect_ticks = 0
        self.direct_connect_last_attempt_tick = nil
    else
        self.direct_connect_attempts_left = 0
    end

    if self.direct_connect_task then
        return
    end

    self.direct_connect_ticks = 0

    logger.info("KoboBluetooth: Starting direct connect loop, attempts:", self.direct_connect_attempts_left)

    self.direct_connect_task = function()
        self:_runDirectConnectTick()
    end

    UIManager:scheduleIn(KoboBluetooth.DIRECT_CONNECT_FIRST_TICK_SECONDS, self.direct_connect_task)
end

---
--- One run of the direct connect loop; schedules the next one while the loop is active.
function KoboBluetooth:_runDirectConnectTick()
    if not self.direct_connect_task or not self.is_auto_connect_active then
        return
    end

    local ticks = self.direct_connect_ticks

    self:_startDelayedDiscovery(ticks)

    local candidates = self:_openPresentInputNodes()

    if self:_isDirectAttemptDue(ticks) and #candidates > 0 then
        self:_makeDirectConnectAttempt(candidates, ticks)
    end

    self:_resumeDiscoveryAfterAttempt(ticks)

    self.direct_connect_ticks = ticks + 1

    if self.direct_connect_task then
        UIManager:scheduleIn(KoboBluetooth.DIRECT_CONNECT_TICK_SECONDS, self.direct_connect_task)
    end
end

---
--- Opens the input node of every paired device whose node exists and returns the
--- paired devices that still have none, the candidates for a direct attempt.
--- The cached Connected flag is not consulted: right after Bluetooth comes back
--- on, the stack may still report the device that was connected before standby
--- as connected, which would skip it; an existing input node is what tells
--- whether a device is really connected.
--- @return table Array of paired devices without an input node
function KoboBluetooth:_openPresentInputNodes()
    local candidates = {}

    for _, device in ipairs(self.device_manager:getDevices()) do
        local has_name = device.name and device.name ~= ""

        if device.paired and has_name and not self:_hasOpenInputReader(device.address) then
            if self.input_handler:findInputNodeForDevice(device) then
                self:_onInputNodeDetected(device)
            else
                table.insert(candidates, device)
            end
        end
    end

    return candidates
end

---
--- Whether the loop should make a background connect attempt on this run: the
--- attempt budget is not used up and the previous attempt has had its time.
--- @param ticks number Runs of the loop so far
--- @return boolean
function KoboBluetooth:_isDirectAttemptDue(ticks)
    if self.direct_connect_attempts_left <= 0 then
        return false
    end

    return self.direct_connect_last_attempt_tick == nil
        or ticks - self.direct_connect_last_attempt_tick >= KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS
end

---
--- Asks the stack to connect to one candidate in the background, the device used
--- last first: that is the device most likely to be switched on, and a direct
--- attempt reaches it within seconds. The stack handles one connection at a time
--- and a failed attempt occupies it for about DIRECT_CONNECT_ATTEMPT_TICKS
--- seconds, so one device per attempt. Discovery is stopped for the attempt,
--- because an attempt made while a scan runs tends to time out even against a
--- device that is on; _resumeDiscoveryAfterAttempt starts it again.
---
--- A direct attempt only reaches the device that was connected last; the stack
--- still knows how to page it. Another paired device is not reached this way
--- (the log shows timeouts even when it is on), whereas the scan sees it within
--- seconds and the connect that follows succeeds at once. So with several
--- paired devices this is the only attempt, and the scan takes over.
---
--- When the background subprocess cannot be started, nothing is reserved:
--- discovery goes on as before and the attempt is due again after
--- DIRECT_CONNECT_ATTEMPT_TICKS runs. If discovery cannot be restarted at that
--- point, it is marked pending, so _startDelayedDiscovery tries again on the
--- following runs.
--- @param candidates table Paired devices without an input node, at least one
--- @param ticks number Runs of the loop so far
function KoboBluetooth:_makeDirectConnectAttempt(candidates, ticks)
    self:_sortByLastConnected(candidates)

    local device = candidates[1]
    local was_discovering = self.is_discovery_active

    if was_discovering then
        DbusAdapter.stopDiscovery()
        self.is_discovery_active = false
    end

    if not self.device_manager:connectDeviceInBackground(device) then
        logger.warn("KoboBluetooth: Background connect to", device.address, "did not start")
        self.direct_connect_last_attempt_tick = ticks

        if was_discovering then
            self.is_discovery_active = DbusAdapter.startDiscovery()
            self.direct_connect_discovery_pending = not self.is_discovery_active
        end

        return
    end

    self.direct_connect_discovery_pending = false
    self.direct_connect_rearm_tick = ticks + KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS
    self.direct_connect_last_attempt_tick = ticks
    self.direct_connect_last_attempt_time = os.time()

    if #self:_getPairedDevices() > 1 then
        self.direct_connect_attempts_left = 0
    else
        self.direct_connect_attempts_left = self.direct_connect_attempts_left - 1
    end
end

---
--- Starts discovery once the loop has run DIRECT_CONNECT_DISCOVERY_DELAY_TICKS
--- times without a background attempt claiming the radio first. A start that
--- fails is tried again on the next run.
--- @param ticks number Runs of the loop so far
function KoboBluetooth:_startDelayedDiscovery(ticks)
    if not self.direct_connect_discovery_pending or ticks < KoboBluetooth.DIRECT_CONNECT_DISCOVERY_DELAY_TICKS then
        return
    end

    if not DbusAdapter.startDiscovery() then
        logger.warn("KoboBluetooth: Discovery did not start, trying again on the next run")

        return
    end

    self.direct_connect_discovery_pending = false
    self.is_discovery_active = true
end

---
--- Resumes discovery once a background attempt has had its time, so the
--- RSSI-based auto-connect finds whatever is switched on. A start that fails
--- is tried again on the next run.
--- @param ticks number Runs of the loop so far
function KoboBluetooth:_resumeDiscoveryAfterAttempt(ticks)
    if not self.direct_connect_rearm_tick or ticks < self.direct_connect_rearm_tick then
        return
    end

    logger.info("KoboBluetooth: Resuming discovery after direct connect attempt")

    if not DbusAdapter.startDiscovery() then
        logger.warn("KoboBluetooth: Discovery did not resume, trying again on the next run")

        return
    end

    self.direct_connect_rearm_tick = nil
    self.is_discovery_active = true
end

---
--- Orders devices so that the one connected most recently comes first.
--- @param devices table Array of device information, sorted in place
function KoboBluetooth:_sortByLastConnected(devices)
    local last = self.plugin and self.plugin.settings and self.plugin.settings.bluetooth_last_connected

    table.sort(devices, function(a, b)
        if (a.address == last) ~= (b.address == last) then
            return a.address == last
        end

        return a.address < b.address
    end)
end

---
--- Stops the direct connect loop.
function KoboBluetooth:_stopDirectConnect()
    self.direct_connect_attempts_left = 0
    self.direct_connect_discovery_pending = false
    self.direct_connect_rearm_tick = nil

    if self.direct_connect_task then
        UIManager:unschedule(self.direct_connect_task)
        self.direct_connect_task = nil
        logger.dbg("KoboBluetooth: Stopped direct connect loop")
    end
end

---
--- Opens the input device of a paired device whose input node has appeared.
--- Mirrors what auto-detection does once the Connected property arrives.
--- @param device table Device information from the device manager
function KoboBluetooth:_onInputNodeDetected(device)
    logger.info("KoboBluetooth: Input node present for", device.name, "- opening without waiting for D-Bus")

    self.device_manager:updateDeviceProperties(device.address, { Connected = true })

    local show_notifications = self.plugin.settings.show_device_ready_notifications ~= false

    if not self.input_handler:openIsolatedInputDevice(device, show_notifications, false) then
        return
    end

    self:_onInputDeviceAutoOpened(device)
end

---
--- Initiates a Bluetooth device scan and shows results.
--- If discovery is already active (e.g., from auto-connect polling), it will
--- immediately show results without starting a new scan.
function KoboBluetooth:scanAndShowDevices()
    if not self:isDeviceSupported() then
        return
    end

    if not self:isBluetoothEnabled() then
        UIManager:show(InfoMessage:new({
            text = _("Please enable Bluetooth first"),
            timeout = 3,
        }))

        return
    end

    if self.is_discovery_active then
        logger.dbg("KoboBluetooth: Discovery already active, showing results immediately")
        local devices = self.device_manager.fetchAllDiscoveredDevices()

        self:showScanResultsMenu(devices)

        return
    end
    self.device_manager:scanForDevices(5, function(devices)
        if devices then
            self:showScanResultsMenu(devices)
        end
    end)
end

---
--- Shows the scan results menu with the given devices.
--- @param devices table Array of discovered device information
function KoboBluetooth:showScanResultsMenu(devices)
    UiMenus.showScanResults(devices, function(device_info)
        self.device_manager:toggleConnection(device_info, function(dev)
            local show_notifications = self.plugin.settings.show_device_ready_notifications ~= false
            self.input_handler:openIsolatedInputDevice(dev, show_notifications, true)

            if self.key_bindings then
                self.key_bindings:startPolling()
            end
        end, function(dev)
            self.input_handler:closeIsolatedInputDevice(dev)
        end)

        self:syncPairedDevicesToSettings()

        self:registerDeviceWithDispatcher(device_info)
    end, function(menu_widget)
        UIManager:close(menu_widget)
        self:scanAndShowDevices()
    end)
end

---
--- Shows a menu of paired devices.
function KoboBluetooth:showPairedDevices()
    if not self:isDeviceSupported() then
        return
    end

    if not self:isBluetoothEnabled() then
        UIManager:show(InfoMessage:new({
            text = _("Please enable Bluetooth first"),
            timeout = 2,
        }))

        return
    end

    -- Sync paired devices to plugin settings when viewing paired devices
    self:syncPairedDevicesToSettings()

    self.paired_devices_menu = UiMenus.showPairedDevices(self:_getPairedDevices(), function(device_info)
        self:showDeviceOptionsMenu(device_info)
    end, function(device_info)
        if self.key_bindings then
            self.key_bindings:showConfigMenu(device_info)
        end
    end, function(menu_widget)
        self:refreshPairedDevicesMenu(menu_widget)
    end)
end

function KoboBluetooth:onCloseWidget()
    logger.dbg("KoboBluetooth: onCloseWidget")

    self:_cleanup(false)
    self.is_closed = true
end

function KoboBluetooth:onClose()
    logger.dbg("KoboBluetooth: onClose")

    self:_cleanup(false)
    self.is_closed = true
end

--- When restarting koreader, dbus monitoring should be stopped.
--- if not, it prevents koreader from restarting.
function KoboBluetooth:onRestart()
    logger.dbg("KoboBluetooth: onRestart")

    self:_cleanup(false)
end

---
--- Called when device is suspended.
--- Always stops polling and monitors, then turns Bluetooth off if it is enabled.
function KoboBluetooth:onSuspend()
    logger.dbg("KoboBluetooth: onSuspend")

    self.bluetooth_was_enabled_before_suspend = false

    if not self:isDeviceSupported() then
        return
    end

    self:_cleanup(false)

    if self:isBluetoothEnabled() then
        self.bluetooth_was_enabled_before_suspend = true
        self:turnBluetoothOff(false)
    end
end

---
--- Called when device resumes from suspend.
--- Re-enables Bluetooth if auto-resume is enabled and it was on before suspend.
function KoboBluetooth:onResume()
    if not self:isDeviceSupported() then
        return
    end

    if not self.plugin or not self.plugin.settings then
        return
    end

    if not self.plugin.settings.enable_bluetooth_auto_resume then
        return
    end

    if not self.bluetooth_was_enabled_before_suspend then
        return
    end

    logger.info("KoboBluetooth: Auto-resuming Bluetooth after device wake")

    -- Call turnBluetoothOn with is_resume=true to use resume-specific WiFi logic
    UIManager:tickAfterNext(function()
        self:turnBluetoothOn(true)
    end)
end

---
--- Called when a Bluetooth device connects via DeviceManager callback.
--- Stops auto-detection polling if disable_auto_detection_after_connect is enabled.
--- Stops auto-connect polling if disable_auto_connect_after_connect is enabled.
--- @param device table Device information
function KoboBluetooth:onDeviceConnected(device)
    if not self.plugin then
        return
    end

    if self.plugin.settings.disable_auto_detection_after_connect then
        logger.info("KoboBluetooth: Device connected, stopping auto-detection polling")
        self:stopAutoDetectionPolling(true)
    end

    if self.plugin.settings.disable_auto_connect_after_connect then
        logger.info("KoboBluetooth: Device connected, stopping auto-connect polling")
        self:stopAutoConnectPolling(true)
    end
end

---
--- Called when an input device is closed via InputDeviceHandler callback.
--- This handles unexpected disconnects detected during polling.
--- Restarts auto-detection polling if no devices remain connected and settings allow.
--- Restarts auto-connect polling if no devices remain connected and settings allow.
--- @param device_address string The Bluetooth address of the disconnected device
--- @param device_path string The input device path that was closed
function KoboBluetooth:onInputDeviceClosed(device_address, device_path)
    if not self.plugin then
        return
    end

    self.device_manager:updateDeviceProperties(device_address, { Connected = false })

    local has_connected_device = next(self.input_handler.isolated_readers) ~= nil

    if has_connected_device then
        return
    end

    if
        self.plugin.settings.enable_auto_detection_polling
        and self.plugin.settings.disable_auto_detection_after_connect
    then
        logger.info("KoboBluetooth: Last input device closed, restarting auto-detection polling")
        self:startAutoDetectionPolling()
    end

    if self.plugin.settings.enable_auto_connect_polling and self.plugin.settings.disable_auto_connect_after_connect then
        logger.info("KoboBluetooth: Last input device closed, restarting auto-connect polling")
        self.is_startup_auto_connect = true
        self:startAutoConnectPolling()
    end
end

---
--- Called when a Bluetooth device disconnects via DeviceManager callback.
--- Restarts auto-detection polling if no devices remain connected and settings allow.
--- Restarts auto-connect polling if no devices remain connected and settings allow.
--- @param device table Device information
function KoboBluetooth:onDeviceDisconnected(device)
    if not self.plugin then
        return
    end

    local devices = self.device_manager:getDevices()
    local has_connected_device = false

    for _, dev in ipairs(devices) do
        if dev.connected then
            has_connected_device = true
            break
        end
    end

    if has_connected_device then
        return
    end

    if
        self.plugin.settings.enable_auto_detection_polling
        and self.plugin.settings.disable_auto_detection_after_connect
    then
        logger.info("KoboBluetooth: Last device disconnected, restarting auto-detection polling")
        self:startAutoDetectionPolling()
    end
    if self.plugin.settings.enable_auto_connect_polling and self.plugin.settings.disable_auto_connect_after_connect then
        logger.info("KoboBluetooth: Last device disconnected, restarting auto-connect polling")
        self.is_startup_auto_connect = true
        self:startAutoConnectPolling()
    end
end

--- Connect to a Bluetooth device via events.
---
--- @param device_address string The Bluetooth device address (MAC or platform-specific identifier) to connect to.
--- @return boolean Retruns true to indicated that no other handler should handle this event.
function KoboBluetooth:onConnectToBluetoothDevice(device_address)
    self:connectToDevice(device_address)

    return true
end

---
--- Called when the reader UI is ready.
--- Adds Bluetooth status to the footer.
function KoboBluetooth:onReaderReady()
    if not self:isDeviceSupported() then
        return
    end

    if not self.ui then
        logger.warn("KoboBluetooth: onReaderReady called but UI not available")

        return
    end

    self:addAdditionalFooterContent(self.ui)
end

---
--- Called when document is closed.
--- Removes Bluetooth status from the footer.
function KoboBluetooth:onCloseDocument()
    if not self:isDeviceSupported() then
        return
    end

    if not self.ui then
        return
    end

    self:removeAdditionalFooterContent(self.ui)
end

---
--- Connects to a Bluetooth device by address.
--- A request ends the background attempts of the direct connect loop; while one
--- of them is still pending, the request waits for it (_connectAfterPendingAttempt).
--- @param address string The Bluetooth address of the device to connect to
--- @param show_notification boolean Optional. Whether to show connection notifications. Defaults to true.
--- @return boolean True if connection was initiated, false otherwise
function KoboBluetooth:connectToDevice(address, show_notification)
    if show_notification == nil then
        show_notification = true
    end
    if not self:isDeviceSupported() then
        logger.warn("KoboBluetooth: Device not supported, cannot connect")

        return false
    end

    if not address then
        logger.warn("KoboBluetooth: No address provided")

        return false
    end

    if not self.device_manager then
        logger.warn("KoboBluetooth: Device manager not available")

        return false
    end

    if not self.plugin then
        logger.warn("KoboBluetooth: Plugin not initialized")

        return false
    end

    local cached_paired_devices = self.plugin.settings.paired_devices

    local cached_device = nil
    for _, device in ipairs(cached_paired_devices) do
        if device.address == address then
            cached_device = device
            break
        end
    end

    local device_name = (cached_device and cached_device.name or "Unknown Device")
    local message = nil

    if show_notification then
        message = InfoMessage:new({
            text = _("Connecting to %s..."):format(device_name),
        })
        UIManager:show(message)
    end

    if not self:isBluetoothEnabled() then
        logger.info("KoboBluetooth: Bluetooth disabled, turning on for connection")

        if message then
            UIManager:close(message)
        end

        local connection_callback = function()
            logger.info("KoboBluetooth: Bluetooth enabled, attempting connection to:", address)
            self:connectToDevice(address, show_notification)
        end

        self:turnBluetoothOn(false, connection_callback)

        if show_notification then
            UIManager:show(InfoMessage:new({
                text = _("Bluetooth enabling, connection will be attempted automatically"),
                timeout = 3,
            }))
        end

        return true
    end

    local paired_devices = self:_getPairedDevices()

    local device_info = nil
    for _, device in ipairs(paired_devices) do
        if device.address == address then
            device_info = device
            break
        end
    end

    if not device_info then
        logger.warn("KoboBluetooth: Device not found in paired list:", address)
        if message then
            UIManager:close(message)
        end

        if show_notification then
            UIManager:show(InfoMessage:new({
                text = _("Device not found in paired list"),
                timeout = 3,
            }))
        end

        return false
    end

    if device_info.connected then
        logger.warn("KoboBluetooth: Device already connected:", address)

        if message then
            UIManager:close(message)
        end

        if show_notification then
            UIManager:show(InfoMessage:new({
                text = _("Device already connected"),
                timeout = 3,
            }))
        end

        return false
    end

    self.direct_connect_attempts_left = 0

    local pending = self:_pendingDirectConnectSeconds()

    if pending > 0 and not self.direct_connect_wait_over then
        if message then
            UIManager:close(message)
        end

        self:_connectAfterPendingAttempt(address, show_notification, pending)

        return true
    end

    logger.info("KoboBluetooth: Connecting to device:", address)
    local connection_result = self.device_manager:connectDevice(device_info, function(dev)
        self.input_handler:openIsolatedInputDevice(dev, false, true)

        if self.key_bindings then
            self.key_bindings:startPolling()
        end
    end)

    if message then
        UIManager:close(message)
    end

    return connection_result
end

---
--- Defers a connection request until a pending background connect attempt has
--- had its time: the attempt occupies the stack, and any other request fails
--- with "in progress" meanwhile. If the attempt connects the requested device in
--- the meantime, nothing more is done. direct_connect_wait_over marks the
--- deferred request so that it is not deferred a second time. The request is
--- kept in direct_connect_deferred so _cancelDeferredConnect can drop it.
--- @param address string The Bluetooth address of the device to connect to
--- @param show_notification boolean Whether to tell the user about the wait
--- @param wait_seconds number Seconds until the pending attempt has had its time
function KoboBluetooth:_connectAfterPendingAttempt(address, show_notification, wait_seconds)
    logger.info("KoboBluetooth: Waiting", wait_seconds, "s for a pending background connect before connecting")

    self:_cancelDeferredConnect()

    self.direct_connect_deferred = function()
        self.direct_connect_deferred = nil

        if self:_hasOpenInputReader(address) then
            logger.info("KoboBluetooth: Device connected while waiting, nothing more to do:", address)

            return
        end

        self.direct_connect_wait_over = true
        self:connectToDevice(address, show_notification)
        self.direct_connect_wait_over = false
    end

    UIManager:scheduleIn(wait_seconds, self.direct_connect_deferred)

    if show_notification then
        UIManager:show(InfoMessage:new({
            text = _("Bluetooth is busy, connecting in a moment..."),
            timeout = wait_seconds,
        }))
    end
end

---
--- Drops a connection request that is waiting for a background attempt (see
--- _connectAfterPendingAttempt). Once Bluetooth has been turned off or the
--- instance has closed, running it would turn Bluetooth back on.
function KoboBluetooth:_cancelDeferredConnect()
    if not self.direct_connect_deferred then
        return
    end

    UIManager:unschedule(self.direct_connect_deferred)
    self.direct_connect_deferred = nil
    logger.dbg("KoboBluetooth: Dropped the waiting connection request")
end

---
--- Refreshes the paired devices menu.
--- @param menu_widget table The menu widget to refresh
function KoboBluetooth:refreshPairedDevicesMenu(menu_widget)
    local paired_devices = self:_getPairedDevices()
    local new_items = {}

    for idx, device in ipairs(paired_devices) do -- luacheck: ignore idx
        local status_text = device.connected and _("Connected") or _("Not connected")

        table.insert(new_items, {
            text = device.name ~= "" and device.name or device.address,
            mandatory = status_text,
            device_info = device,
        })
    end

    menu_widget:switchItemTable(nil, new_items)
end

---
--- Shows device options menu.
--- @param device_info table Device information
function KoboBluetooth:showDeviceOptionsMenu(device_info)
    local has_keybindings = false

    if self.key_bindings then
        local bindings = self.key_bindings:getDeviceBindings(device_info.address)
        has_keybindings = next(bindings) ~= nil
    end

    local options = {
        show_connect = not device_info.connected,
        show_disconnect = device_info.connected,
        show_configure_keys = self.key_bindings ~= nil and device_info.connected,
        show_reset_keybindings = has_keybindings,
        show_trust = not device_info.trusted,
        show_untrust = device_info.trusted,
        show_forget = true,

        on_connect = function()
            self.device_manager:connectDevice(device_info, function(dev)
                local show_notifications = self.plugin.settings.show_device_ready_notifications ~= false
                self.input_handler:openIsolatedInputDevice(dev, show_notifications, true)
            end)
        end,

        on_disconnect = function()
            self.device_manager:disconnectDevice(device_info, function(dev)
                self.input_handler:closeIsolatedInputDevice(dev)
            end)
        end,

        on_configure_keys = function()
            if self.key_bindings then
                self.key_bindings:showConfigMenu(device_info)
            end
        end,

        on_reset_keybindings = function()
            UIManager:show(ConfirmBox:new({
                text = _("Are you sure you want to reset all key bindings for this device?"),
                ok_text = _("Reset"),
                ok_callback = function()
                    if self.key_bindings then
                        self.key_bindings:clearDeviceBindings(device_info.address)
                        self:refreshDeviceOptionsMenu(self.device_options_menu, device_info)
                    end
                end,
            }))
        end,

        on_trust = function()
            self.device_manager:trustDevice(device_info)
        end,

        on_untrust = function()
            self.device_manager:untrustDevice(device_info)
        end,

        on_forget = function()
            self.device_manager:removeDevice(device_info, function(dev)
                self.input_handler:closeIsolatedInputDevice(dev)
                self:syncPairedDevicesToSettings()
            end)
        end,
    }

    local on_action_complete = function()
        if self.paired_devices_menu then
            self:refreshPairedDevicesMenu(self.paired_devices_menu)
        end

        if self.device_options_menu then
            self:refreshDeviceOptionsMenu(self.device_options_menu, device_info)
        end
    end

    self.device_options_menu = UiMenus.showDeviceOptionsMenu(device_info, options, on_action_complete)
end

---
--- Refreshes the device options menu.
--- Closes and reopens the dialog since ButtonDialog doesn't support in-place updates.
--- @param menu_widget table|nil The menu widget to refresh (ButtonDialog), or nil
--- @param device_info table Device information to refresh
function KoboBluetooth:refreshDeviceOptionsMenu(menu_widget, device_info)
    if menu_widget then
        UIManager:close(menu_widget)
    end

    local updated_device = self.device_manager:getDeviceByAddress(device_info.address)

    if not updated_device then
        self.device_options_menu = nil

        return
    end

    self:showDeviceOptionsMenu(updated_device)
end

---
--- Redraws KOReader's menu if it is still open. The menu redraws itself right
--- after a tap, which is too early for an enable that completes asynchronously.
--- @param touchmenu_instance table|nil Menu that invoked the callback
function KoboBluetooth:_refreshTouchMenu(touchmenu_instance)
    if touchmenu_instance and UIManager:isWidgetShown(touchmenu_instance.show_parent) then
        touchmenu_instance:updateItems()
    end
end

---
--- Registers Bluetooth submenu under Network settings.
--- Only adds menu if device is supported.
--- @param menu_items table Menu items table to populate.
function KoboBluetooth:addToMainMenu(menu_items)
    if not self:isDeviceSupported() then
        return
    end

    menu_items.bluetooth = {
        text = _("Bluetooth"),
        sorting_hint = "network",
        sub_item_table = {
            {
                text = _("Enable/Disable"),
                checked_func = function()
                    return self:isBluetoothEnabled()
                end,
                callback = function(touchmenu_instance)
                    if self:isBluetoothEnabled() then
                        self:turnBluetoothOff()
                    else
                        self:turnBluetoothOn(false, function()
                            self:_refreshTouchMenu(touchmenu_instance)
                        end)
                    end
                end,
            },
            {
                text = _("Scan for devices"),
                enabled_func = function()
                    return self:isBluetoothEnabled()
                end,
                callback = function()
                    self:scanAndShowDevices()
                end,
            },
            {
                text = _("Paired devices"),
                enabled_func = function()
                    return self:isBluetoothEnabled()
                end,
                callback = function()
                    self:showPairedDevices()
                end,
            },
            {
                text = _("Settings"),
                sub_item_table = {
                    {
                        text = _("Auto-resume after wake"),
                        help_text = _(
                            "Automatically re-enable Bluetooth after device wakes from sleep if it was on before suspend."
                        ),
                        checked_func = function()
                            return self.plugin.settings.enable_bluetooth_auto_resume
                        end,
                        callback = function()
                            self.plugin.settings.enable_bluetooth_auto_resume =
                                not self.plugin.settings.enable_bluetooth_auto_resume
                            self.plugin:saveSettings()
                        end,
                    },
                    {
                        text = _("Enable on startup"),
                        help_text = _(
                            "Turn Bluetooth on when KOReader starts, for example after a reboot. Uses more battery if you do not need Bluetooth every time you read."
                        ),
                        checked_func = function()
                            return self.plugin.settings.enable_bluetooth_on_startup == true
                        end,
                        callback = function()
                            self.plugin.settings.enable_bluetooth_on_startup =
                                not self.plugin.settings.enable_bluetooth_on_startup
                            self.plugin:saveSettings()
                        end,
                    },
                    {
                        text = _("Show status in footer"),
                        help_text = _(
                            "Display Bluetooth status in the reader's footer bar. Shows an icon or text indicating whether Bluetooth is enabled or disabled."
                        ),
                        checked_func = function()
                            return self:isFooterStatusEnabled()
                        end,
                        callback = function()
                            local current = self:isFooterStatusEnabled()
                            self.plugin.settings.show_bluetooth_footer_status = not current
                            self.plugin:saveSettings()
                            UIManager:broadcastEvent(Event:new("RefreshAdditionalContent"))
                        end,
                    },
                    {
                        text = _("Auto-detection"),
                        sub_item_table = {
                            {
                                text = _("Auto-detect connecting devices"),
                                help_text = _(
                                    "When enabled, automatically opens input handlers for devices that reconnect (e.g., after waking from sleep). For devices that don't auto-connect, use the dispatcher 'Connect to device' action instead."
                                ),
                                checked_func = function()
                                    return self.plugin and self.plugin.settings.enable_auto_detection_polling
                                end,
                                callback = function()
                                    if self.plugin then
                                        self.plugin.settings.enable_auto_detection_polling =
                                            not self.plugin.settings.enable_auto_detection_polling
                                        self.plugin:saveSettings()

                                        if self.plugin.settings.enable_auto_detection_polling then
                                            if self:isBluetoothEnabled() then
                                                self:startAutoDetectionPolling()
                                            end
                                        else
                                            self:stopAutoDetectionPolling(true)
                                        end
                                    end
                                end,
                            },
                            {
                                text = _("Stop detection after connection"),
                                help_text = _(
                                    "When enabled, stops polling once a device successfully connects. Disable to keep detecting additional devices."
                                ),
                                enabled_func = function()
                                    return self.plugin and self.plugin.settings.enable_auto_detection_polling
                                end,
                                checked_func = function()
                                    return self.plugin and self.plugin.settings.disable_auto_detection_after_connect
                                end,
                                callback = function()
                                    if self.plugin then
                                        self.plugin.settings.disable_auto_detection_after_connect =
                                            not self.plugin.settings.disable_auto_detection_after_connect
                                        self.plugin:saveSettings()
                                    end
                                end,
                            },
                        },
                    },
                    {
                        text = _("Auto-connect"),
                        separator = true,
                        sub_item_table = {
                            {
                                text = _("Auto-connect to nearby devices"),
                                help_text = _(
                                    "When enabled, automatically scans for and connects to nearby paired and trusted Bluetooth devices. This is useful for devices that don't auto-reconnect on their own."
                                ),
                                checked_func = function()
                                    return self.plugin and self.plugin.settings.enable_auto_connect_polling
                                end,
                                callback = function()
                                    if self.plugin then
                                        self.plugin.settings.enable_auto_connect_polling =
                                            not self.plugin.settings.enable_auto_connect_polling
                                        self.plugin:saveSettings()

                                        if self.plugin.settings.enable_auto_connect_polling then
                                            if self:isBluetoothEnabled() then
                                                self.is_startup_auto_connect = true
                                                self:startAutoConnectPolling(true)
                                            end
                                        else
                                            self:stopAutoConnectPolling(true)
                                        end
                                    end
                                end,
                            },
                            {
                                text = _("Stop auto-connect after connection"),
                                help_text = _(
                                    "When enabled, stops scanning once a device successfully connects. Disable to keep scanning for additional devices."
                                ),
                                enabled_func = function()
                                    return self.plugin and self.plugin.settings.enable_auto_connect_polling
                                end,
                                checked_func = function()
                                    return self.plugin and self.plugin.settings.disable_auto_connect_after_connect
                                end,
                                callback = function()
                                    if self.plugin then
                                        self.plugin.settings.disable_auto_connect_after_connect =
                                            not self.plugin.settings.disable_auto_connect_after_connect
                                        self.plugin:saveSettings()
                                    end
                                end,
                            },
                        },
                    },
                    {
                        text = _("Dismiss pop-ups with button press"),
                        help_text = _(
                            "Allow any Bluetooth button to close notifications and dialogs. When disabled, buttons only perform their assigned actions."
                        ),
                        checked_func = function()
                            return self.plugin and self.plugin.settings.dismiss_widgets_on_button ~= false
                        end,
                        callback = function()
                            if self.plugin then
                                local current_enabled = self.plugin.settings.dismiss_widgets_on_button ~= false
                                self.plugin.settings.dismiss_widgets_on_button = not current_enabled
                                self.plugin:saveSettings()
                            end
                        end,
                    },
                    {
                        text = _("Swap page-turn buttons when screen is inverted"),
                        help_text = _(
                            "Reverse next/previous page buttons while the screen is rotated 180°. Useful for a remote attached to the device, so the upper button keeps its action when you turn the device around."
                        ),
                        checked_func = function()
                            return self.plugin and self.plugin.settings.swap_page_turn_when_inverted == true
                        end,
                        callback = function()
                            if self.plugin then
                                self.plugin.settings.swap_page_turn_when_inverted =
                                    not self.plugin.settings.swap_page_turn_when_inverted
                                self.plugin:saveSettings()
                            end
                        end,
                    },
                    {
                        text = _("Show device ready notifications"),
                        help_text = _(
                            "Show notification when Bluetooth input device connects and is ready. Disable to reduce notification noise on reconnections."
                        ),
                        checked_func = function()
                            return self.plugin and self.plugin.settings.show_device_ready_notifications ~= false
                        end,
                        callback = function()
                            if self.plugin then
                                local current_enabled = self.plugin.settings.show_device_ready_notifications ~= false
                                self.plugin.settings.show_device_ready_notifications = not current_enabled
                                self.plugin:saveSettings()
                            end
                        end,
                    },
                },
            },
        },
    }
end

---
--- Syncs paired devices from Bluetooth to plugin settings.
--- Should be called whenever paired devices are loaded from Bluetooth.
function KoboBluetooth:syncPairedDevicesToSettings()
    if not self:isDeviceSupported() then
        return
    end

    if not self:isBluetoothEnabled() then
        logger.dbg("KoboBluetooth: Bluetooth not enabled, cannot sync paired devices")

        return
    end

    if not self.plugin or not self.device_manager then
        return
    end

    local paired_devices = self:_getPairedDevices()

    -- Store simplified device info in settings (address and name only)
    self.plugin.settings.paired_devices = {}

    for _, device in ipairs(paired_devices) do
        table.insert(self.plugin.settings.paired_devices, {
            address = device.address,
            name = device.name,
        })
    end

    self.plugin:saveSettings()

    logger.info("KoboBluetooth: Synced", #self.plugin.settings.paired_devices, "paired devices to settings")
end

--- Handle dispatcher Bluetooth actions
--
-- This dispatcher receives a string `action_id` and calls the appropriate
-- Bluetooth control method on the `KoboBluetooth` instance.
--
-- Supported `action_id` values:
--   * "enable"  - turns Bluetooth on (calls `turnBluetoothOn`)
--   * "disable" - turns Bluetooth off (calls `turnBluetoothOff(true)`)
--   * "toggle"  - toggles Bluetooth state (calls `toggleBluetooth(true)`)
--   * "scan"    - starts a device scan and shows results (calls `scanAndShowDevices`)
--
-- Any other `action_id` values are ignored (no-op).
--
-- @param action_id string Identifier of the action to perform.
-- @return nil
function KoboBluetooth:onBluetoothAction(action_id)
    if action_id == "enable" then
        self:turnBluetoothOn()
    elseif action_id == "disable" then
        self:turnBluetoothOff(true)
    elseif action_id == "toggle" then
        self:toggleBluetooth(true)
    elseif action_id == "scan" then
        self:scanAndShowDevices()
    end
end

---
--- Toggles Bluetooth on or off.
--- If Bluetooth is enabled, turns it off. Otherwise, turns it on.
--- @param show_popup boolean Whether to show popup notifications when turning off. Only affects behavior when turning Bluetooth off (parameter is ignored when turning on). Optional, defaults to true.
function KoboBluetooth:toggleBluetooth(show_popup)
    if show_popup == nil then
        show_popup = true
    end

    if self:isBluetoothEnabled() then
        self:turnBluetoothOff(show_popup)

        return
    end

    self:turnBluetoothOn()
end

---
--- Registers all Bluetooth control actions with the dispatcher.
--- Includes enable, disable, toggle, and scan actions.
function KoboBluetooth:registerBluetoothActionsWithDispatcher()
    if not self:isDeviceSupported() then
        return
    end

    local Dispatcher = require("dispatcher")

    local actions = {
        {
            id = "enable",
            title = _("Enable Bluetooth"),
        },
        {
            id = "disable",
            title = _("Disable Bluetooth"),
        },
        {
            id = "toggle",
            title = _("Toggle Bluetooth"),
        },
        {
            id = "scan",
            title = _("Scan for Bluetooth Devices"),
        },
    }

    for idx, action in ipairs(actions) do
        Dispatcher:registerAction(action.id, {
            category = "none",
            event = "BluetoothAction",
            arg = action.id,
            title = action.title,
            device = true,
            separator = (idx == #actions) and true or nil,
        })

        logger.dbg("KoboBluetooth: Registered dispatcher action:", action.id)
    end
end

---
--- Registers a single Bluetooth device with the dispatcher.
--- @param device table Device info with address and name fields
function KoboBluetooth:registerDeviceWithDispatcher(device)
    if not self.plugin or not device then
        return
    end

    local Dispatcher = require("dispatcher")
    local T = require("ffi/util").template

    local device_name = device.name ~= "" and device.name or device.address
    local action_id = "bluetooth_connect_" .. device.address:gsub(":", "_")

    -- Skip if already registered
    if self.dispatcher_registered_devices[action_id] then
        logger.dbg("KoboBluetooth: Device already registered:", action_id)
        return
    end

    Dispatcher:registerAction(action_id, {
        category = "none",
        event = "ConnectToBluetoothDevice",
        arg = device.address,
        title = T(_("Connect to %1"), device_name),
        device = true,
    })

    self.dispatcher_registered_devices[action_id] = true

    logger.dbg("KoboBluetooth: Registered dispatcher action:", action_id, "for device:", device_name)
end

---
--- Registers all paired devices with the dispatcher.
--- Uses stored settings so it works even when Bluetooth is off.
function KoboBluetooth:registerPairedDevicesWithDispatcher()
    if not self:isDeviceSupported() then
        return
    end

    if not self.plugin then
        return
    end

    -- Try to sync from Bluetooth if it's enabled
    if self:isBluetoothEnabled() then
        self:syncPairedDevicesToSettings()
    end

    local paired_devices = self.plugin.settings.paired_devices

    if not paired_devices or #paired_devices == 0 then
        logger.dbg("KoboBluetooth: No paired devices in settings, skipping dispatcher registration")

        return
    end

    logger.info("KoboBluetooth: Registering dispatcher actions for", #paired_devices, "paired devices")

    for _, device in ipairs(paired_devices) do
        self:registerDeviceWithDispatcher(device)
    end
end

---
--- Factory method to create device-specific Bluetooth instance.
--- Detects the device type and returns the appropriate implementation.
--- For Libra 2 devices, returns Libra2Bluetooth subclass.
--- For Clara 2E devices, returns Clara2EBluetooth subclass.
--- For MTK devices, returns MTKBluetooth subclass.
--- For unsupported devices, returns base KoboBluetooth instance.
--- @return self Device-specific instance
function KoboBluetooth.create()
    if Device:isKobo() and Device.model == "Kobo_io" then
        local Libra2Bluetooth = require("src/lib/bluetooth/implementations/libra2_bluetooth")

        return Libra2Bluetooth:new()
    elseif Device:isKobo() and Device.model == "Kobo_goldfinch" then
        local Clara2EBluetooth = require("src/lib/bluetooth/implementations/clara2e_bluetooth")

        return Clara2EBluetooth:new()
    elseif Device:isKobo() and Device.isMTK() then
        local MTKBluetooth = require("src/lib/bluetooth/implementations/mtk_bluetooth")

        return MTKBluetooth:new()
    end

    -- Return base instance for unsupported devices
    return KoboBluetooth:new()
end

return KoboBluetooth
