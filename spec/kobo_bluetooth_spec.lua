---
-- Unit tests for KoboBluetooth base class module.
-- Tests focus on:
-- 1. Factory method (device detection and correct class instantiation)
-- 2. Base class behavior (error throwing for required overrides, no-ops for optional)
-- 3. Generic functionality (UI, menus, settings, auto-detection)
--
-- Device-specific behavior is tested in implementation-specific test files:
-- - spec/lib/bluetooth/implementations/mtk_bluetooth_spec.lua

local helper = require("spec.helper")

describe("KoboBluetooth", function()
    local KoboBluetooth
    local WmtPower
    local Device
    local UIManager
    local mock_plugin

    _G.resetAllMocks = resetAllMocks

    setup(function()
        -- Load the modules
        Device = require("device")
        UIManager = require("ui/uimanager")
        KoboBluetooth = require("src.kobo_bluetooth")
        WmtPower = require("src/lib/bluetooth/wmt_power")
    end)

    before_each(function()
        -- Reset UI manager state
        UIManager:_reset()

        -- Reset device to default MTK Kobo
        Device._isMTK = true
        Device.isKobo = function()
            return true
        end

        mock_plugin = {
            settings = {
                paired_devices = {},
            },
            saveSettings = function() end,
        }

        -- Reset all mocks to default behavior
        resetAllMocks()
    end)

    -- Makes the input node of every device exist, so that a device that connects is opened at once
    local function stubInputNodePresent(instance)
        instance.input_handler.findInputNodeForDevice = function()
            return "/dev/input/event4"
        end
    end

    describe("Factory method", function()
        describe("create()", function()
            it("should return MTKBluetooth instance on MTK device", function()
                Device._isMTK = true
                Device.isKobo = function()
                    return true
                end
                local instance = KoboBluetooth.create()
                -- MTK instances inherit the base class name
                assert.equals("kobo_bluetooth", instance.name)
                assert.is_true(instance:isDeviceSupported())
            end)

            it("should return base KoboBluetooth instance on non-MTK Kobo device", function()
                Device._isMTK = false
                Device.isKobo = function()
                    return true
                end
                local instance = KoboBluetooth.create()
                assert.equals("kobo_bluetooth", instance.name)
                assert.is_false(instance:isDeviceSupported())
            end)

            it("should return base KoboBluetooth instance on non-Kobo device", function()
                Device._isMTK = false
                Device.isKobo = function()
                    return false
                end
                local instance = KoboBluetooth.create()
                assert.equals("kobo_bluetooth", instance.name)
                assert.is_false(instance:isDeviceSupported())
            end)
        end)
    end)

    describe("Base class behavior", function()
        describe("isDeviceSupported", function()
            it("should return false in base class (requires subclass override)", function()
                local instance = KoboBluetooth:new()
                assert.is_false(instance:isDeviceSupported())
            end)
        end)

        describe("Required override methods", function()
            it("turnBluetoothOn should throw error in base class", function()
                local instance = KoboBluetooth:new()
                instance:initWithPlugin(mock_plugin)

                assert.has_error(
                    function()
                        instance:turnBluetoothOn()
                    end,
                    "KoboBluetooth:turnBluetoothOn(is_resume, on_complete) must be overridden by device-specific implementation"
                )
            end)

            it("turnBluetoothOff should throw error in base class", function()
                local instance = KoboBluetooth:new()
                instance.bluetooth_standby_prevented = true

                assert.has_error(function()
                    instance:turnBluetoothOff()
                end, "KoboBluetooth:turnBluetoothOff() must be overridden by device-specific implementation")
            end)
        end)

        describe("Optional override methods", function()
            it("onResume should be no-op in base class", function()
                local instance = KoboBluetooth:new()
                -- Should not throw error
                assert.has_no_errors(function()
                    instance:onResume()
                end)
            end)
        end)
    end)

    describe("Generic functionality", function()
        -- These tests use the factory method to get the correct implementation
        -- since they test generic functionality that depends on device-specific methods

        describe("addToMainMenu", function()
            it("should not add menu item on unsupported device", function()
                Device._isMTK = false
                local instance = KoboBluetooth.create()
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                assert.is_nil(menu_items.bluetooth)
            end)

            it("should add bluetooth menu item on supported device", function()
                Device._isMTK = true
                local instance = KoboBluetooth.create()
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                assert.is_not_nil(menu_items.bluetooth)
                assert.are.equal("Bluetooth", menu_items.bluetooth.text)
                assert.are.equal("network", menu_items.bluetooth.sorting_hint)
            end)

            it("should have submenu structure", function()
                Device._isMTK = true
                local instance = KoboBluetooth.create()
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                assert.is_not_nil(menu_items.bluetooth.sub_item_table)
                assert.are.equal(4, #menu_items.bluetooth.sub_item_table)
            end)

            it("should have Settings submenu with Auto-detection and Auto-connect options", function()
                Device._isMTK = true
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                local settings_item = menu_items.bluetooth.sub_item_table[4]
                assert.are.equal("Settings", settings_item.text)
                assert.is_not_nil(settings_item.sub_item_table)
                assert.are.equal(8, #settings_item.sub_item_table)

                local enable_on_startup = settings_item.sub_item_table[2]
                assert.are.equal("Enable on startup", enable_on_startup.text)
                assert.is_false(enable_on_startup.checked_func())
                enable_on_startup.callback()
                assert.is_true(enable_on_startup.checked_func())
                assert.is_true(mock_plugin.settings.enable_bluetooth_on_startup)

                local auto_detection = settings_item.sub_item_table[4]
                assert.are.equal("Auto-detection", auto_detection.text)
                assert.is_not_nil(auto_detection.sub_item_table)
                assert.are.equal(2, #auto_detection.sub_item_table)

                local auto_connect = settings_item.sub_item_table[5]
                assert.are.equal("Auto-connect", auto_connect.text)
                assert.is_not_nil(auto_connect.sub_item_table)
                assert.are.equal(2, #auto_connect.sub_item_table)

                local swap_when_inverted = settings_item.sub_item_table[7]
                assert.are.equal("Swap page-turn buttons when screen is inverted", swap_when_inverted.text)
                assert.is_false(swap_when_inverted.checked_func())
                swap_when_inverted.callback()
                assert.is_true(swap_when_inverted.checked_func())
                assert.is_true(mock_plugin.settings.swap_page_turn_when_inverted)
            end)
        end)

        describe("isBluetoothEnabled", function()
            it("should return true when D-Bus returns 'boolean true'", function()
                setMockPopenOutput("variant boolean true")
                local instance = KoboBluetooth.create()
                assert.is_true(instance:isBluetoothEnabled())
            end)

            it("should return false when D-Bus returns 'boolean false'", function()
                setMockPopenOutput("variant boolean false")
                local instance = KoboBluetooth.create()
                assert.is_false(instance:isBluetoothEnabled())
            end)

            it("should return false when D-Bus command fails", function()
                setMockPopenOutput("")
                local instance = KoboBluetooth.create()
                assert.is_false(instance:isBluetoothEnabled())
            end)

            it("should return false on unsupported device", function()
                Device._isMTK = false
                local instance = KoboBluetooth.create()
                assert.is_false(instance:isBluetoothEnabled())
            end)
        end)

        describe("init", function()
            it("should initialize on supported device", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                assert.is_not_nil(instance)
                assert.is_not_nil(instance.device_manager)
                assert.is_not_nil(instance.input_handler)
            end)

            it("should prevent standby if Bluetooth is enabled on startup", function()
                setMockPopenOutput("variant boolean true")
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                assert.are.equal(1, UIManager._prevent_standby_calls)
                assert.is_true(instance.bluetooth_standby_prevented)
            end)

            it("should not wait for the input node of a device reported as connected on startup", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Name"
            variant string "Test Remote"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
      ]
   )
]])

                local InputDeviceHandler = require("src/lib/bluetooth/input_device_handler")
                local original_wait = InputDeviceHandler.waitForBluetoothInputDevice
                local waits = 0
                InputDeviceHandler.waitForBluetoothInputDevice = function()
                    waits = waits + 1

                    return nil
                end

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                InputDeviceHandler.waitForBluetoothInputDevice = original_wait

                assert.is_true(instance.device_manager:getDeviceByAddress("00:11:22:33:44:55").connected)
                assert.are.equal(0, waits)
                assert.is_nil(instance.input_handler:getIsolatedReader("00:11:22:33:44:55"))
                assert.is_not_nil(instance.input_handler.node_waits["00:11:22:33:44:55"])

                -- Closing the instance ends the wait for the late node
                instance:onCloseWidget()
                assert.is_nil(next(instance.input_handler.node_waits))
            end)
        end)

        describe("exit hook", function()
            local original_device_exit
            local device_exit_calls
            local turn_off_calls

            local function createSpiedInstance()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                UIManager:_reset()

                instance.turnBluetoothOff = function(_, show_popup)
                    table.insert(turn_off_calls, show_popup)
                end

                return instance
            end

            before_each(function()
                original_device_exit = Device.exit
                Device._kobo_bluetooth_original_exit = nil
                device_exit_calls = 0
                turn_off_calls = {}
                Device.exit = function()
                    device_exit_calls = device_exit_calls + 1
                end
            end)

            after_each(function()
                Device.exit = original_device_exit
                Device._kobo_bluetooth_original_exit = nil
                UIManager._exit_code = nil
            end)

            it("turns Bluetooth off without a popup when KOReader exits to Nickel", function()
                setMockPopenOutput("variant boolean true")
                createSpiedInstance()
                UIManager._exit_code = 0

                Device:exit()

                assert.are.same({ false }, turn_off_calls)
                assert.are.equal(1, device_exit_calls)
            end)

            it("turns Bluetooth off on a power-off or reboot", function()
                setMockPopenOutput("variant boolean true")
                createSpiedInstance()
                UIManager._exit_code = 88

                Device:exit()

                assert.are.equal(1, #turn_off_calls)
            end)

            it("turns Bluetooth off when the exit code is unknown", function()
                setMockPopenOutput("variant boolean true")
                createSpiedInstance()

                Device:exit()

                assert.are.equal(1, #turn_off_calls)
            end)

            it("leaves Bluetooth on for a restart and for USB mode", function()
                setMockPopenOutput("variant boolean true")
                createSpiedInstance()

                UIManager._exit_code = 85
                Device:exit()
                UIManager._exit_code = 86
                Device:exit()

                assert.are.equal(0, #turn_off_calls)
                assert.are.equal(2, device_exit_calls)
            end)

            it("does nothing when Bluetooth is off", function()
                setMockPopenOutput("variant boolean false")
                createSpiedInstance()
                UIManager._exit_code = 0

                Device:exit()

                assert.are.equal(0, #turn_off_calls)
                assert.are.equal(1, device_exit_calls)
            end)

            it("is installed once although initWithPlugin runs again", function()
                setMockPopenOutput("variant boolean true")
                local instance = createSpiedInstance()
                instance:initWithPlugin(mock_plugin)
                UIManager._exit_code = 0

                Device:exit()

                assert.are.equal(1, #turn_off_calls)
                assert.are.equal(1, device_exit_calls)
            end)

            it("still exits when turning Bluetooth off raises an error", function()
                setMockPopenOutput("variant boolean true")
                local instance = createSpiedInstance()
                instance.turnBluetoothOff = function()
                    error("boom")
                end
                UIManager._exit_code = 0

                Device:exit()

                assert.are.equal(1, device_exit_calls)
            end)

            it("is not installed on unsupported devices", function()
                Device._isMTK = false
                Device.isKobo = function()
                    return false
                end
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                assert.is_nil(Device._kobo_bluetooth_original_exit)
            end)
        end)

        describe("onSuspend", function()
            it("should turn off Bluetooth when suspending and device is supported and Bluetooth is enabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Reset UIManager to clear any init popups
                UIManager:_reset()

                -- Spy on turnBluetoothOff to verify it's called
                local turnBluetoothOff_called = false
                local original_turnBluetoothOff = instance.turnBluetoothOff
                instance.turnBluetoothOff = function(self, show_popup)
                    turnBluetoothOff_called = true

                    return original_turnBluetoothOff(self, show_popup)
                end

                instance:onSuspend()

                -- Verify turnBluetoothOff was called
                assert.is_true(turnBluetoothOff_called)
                -- Verify Bluetooth was turned off without popup
                assert.are.equal(0, #UIManager._shown_widgets)
            end)

            it("should not turn off Bluetooth if already off", function()
                setMockPopenOutput("variant boolean false")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Spy on turnBluetoothOff to verify it's NOT called
                local turnBluetoothOff_called = false
                local original_turnBluetoothOff = instance.turnBluetoothOff
                instance.turnBluetoothOff = function(self, show_popup)
                    turnBluetoothOff_called = true

                    return original_turnBluetoothOff(self, show_popup)
                end

                instance:onSuspend()

                -- Verify turnBluetoothOff was NOT called (Bluetooth already off)
                assert.is_false(turnBluetoothOff_called)
            end)

            it("should stop key-binding polling even when Bluetooth is already off", function()
                setMockPopenOutput("variant boolean false")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local stop_polling_called = false
                instance.key_bindings.stopPolling = function()
                    stop_polling_called = true
                end

                instance:onSuspend()

                assert.is_true(stop_polling_called)
            end)
        end)
        describe("standby prevention pairing", function()
            it("should pair preventStandby and allowStandby calls correctly", function()
                setMockExecuteResult(0)
                setMockPopenOutput("variant boolean false")
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:turnBluetoothOn()
                assert.are.equal(1, UIManager._prevent_standby_calls)
                assert.are.equal(0, UIManager._allow_standby_calls)
                assert.is_true(instance.bluetooth_standby_prevented)

                setMockPopenOutput("variant boolean true")

                -- Turn OFF
                instance:turnBluetoothOff()
                assert.are.equal(1, UIManager._prevent_standby_calls)
                assert.are.equal(1, UIManager._allow_standby_calls)
                assert.is_false(instance.bluetooth_standby_prevented)
            end)

            it("should handle multiple ON/OFF cycles", function()
                setMockExecuteResult(0)
                setMockPopenOutput("variant boolean false")
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:turnBluetoothOn()
                setMockPopenOutput("variant boolean true")
                instance:turnBluetoothOff()

                setMockPopenOutput("variant boolean false")

                instance:turnBluetoothOn()
                setMockPopenOutput("variant boolean true")
                instance:turnBluetoothOff()

                assert.are.equal(2, UIManager._prevent_standby_calls)
                assert.are.equal(2, UIManager._allow_standby_calls)
                assert.is_false(instance.bluetooth_standby_prevented)
            end)
        end)

        describe("event emission", function()
            it("should emit BluetoothStateChanged event with state=true when turning ON", function()
                setMockExecuteResult(0)
                setMockPopenOutput("variant boolean false")
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance:turnBluetoothOn()

                assert.are.equal(1, #UIManager._send_event_calls)
                assert.are.equal("BluetoothStateChanged", UIManager._send_event_calls[1].event.name)
                assert.is_true(UIManager._send_event_calls[1].event.args[1].state)
            end)

            it("should emit BluetoothStateChanged event with state=false when turning OFF", function()
                setMockExecuteResult(0)
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.bluetooth_standby_prevented = true
                instance:turnBluetoothOff()

                assert.are.equal(1, #UIManager._send_event_calls)
                assert.are.equal("BluetoothStateChanged", UIManager._send_event_calls[1].event.name)
                assert.is_false(UIManager._send_event_calls[1].event.args[1].state)
            end)
        end)

        describe("refreshPairedDevicesMenu", function()
            it("should update menu items with current device status", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local mock_menu = {
                    item_table = {},
                    switchItemTable = function(self, title, new_items)
                        self.item_table = new_items
                        self._switch_called = true
                        self._switch_title = title
                    end,
                    _switch_called = false,
                    _switch_title = nil,
                }

                local test_devices = {
                    {
                        name = "Test Device 1",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        paired = true,
                    },
                    {
                        name = "Test Device 2",
                        address = "AA:BB:CC:DD:EE:FF",
                        connected = false,
                        paired = true,
                    },
                }

                instance.device_manager.devices_cache = test_devices

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self)
                    -- Do nothing - keep the test data
                end

                instance:refreshPairedDevicesMenu(mock_menu)

                assert.is_true(mock_menu._switch_called)
                assert.are.equal(2, #mock_menu.item_table)
                assert.are.equal("Test Device 1", mock_menu.item_table[1].text)
                assert.are.equal("Connected", mock_menu.item_table[1].mandatory)
                assert.are.equal("Test Device 2", mock_menu.item_table[2].text)
                assert.are.equal("Not connected", mock_menu.item_table[2].mandatory)
            end)

            it("should handle devices without names", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local mock_menu = {
                    item_table = {},
                    switchItemTable = function(self, title, new_items)
                        self.item_table = new_items
                        self._switch_called = true
                    end,
                    _switch_called = false,
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshPairedDevicesMenu(mock_menu)

                assert.is_true(mock_menu._switch_called)
                assert.are.equal(1, #mock_menu.item_table)
                assert.are.equal("00:11:22:33:44:55", mock_menu.item_table[1].text)
            end)
        end)

        describe("refreshDeviceOptionsMenu", function()
            it("should close old menu and show new one when device is connected", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local mock_menu = { _is_old_menu = true }

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                }

                instance.device_manager.devices_cache = {
                    ["00:11:22:33:44:55"] = {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                -- Old menu should be closed
                assert.are.equal(1, #UIManager._close_calls)
                assert.are.equal(mock_menu, UIManager._close_calls[1].widget)

                -- New menu should be shown (ButtonDialog)
                assert.is_true(#UIManager._show_calls > 0)
                local new_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(new_dialog)
                -- Check it's a ButtonDialog with disconnect button (device is connected)
                assert.is_not_nil(new_dialog.buttons)
                assert.are.equal("Disconnect", new_dialog.buttons[1][1].text)
            end)

            it("should close old menu and show new one when device is disconnected", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local mock_menu = { _is_old_menu = true }

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                }

                instance.device_manager.devices_cache = {
                    ["00:11:22:33:44:55"] = {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                -- Old menu should be closed
                assert.are.equal(1, #UIManager._close_calls)
                assert.are.equal(mock_menu, UIManager._close_calls[1].widget)

                -- New menu should be shown (ButtonDialog)
                assert.is_true(#UIManager._show_calls > 0)
                local new_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(new_dialog)
                -- Check it's a ButtonDialog with connect button (device is disconnected)
                assert.is_not_nil(new_dialog.buttons)
                assert.are.equal("Connect", new_dialog.buttons[1][1].text)
            end)

            it(
                "should show configure keys button only when device is connected and key_bindings is available",
                function()
                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)

                    instance.key_bindings = {
                        showConfigMenu = function() end,
                        getDeviceBindings = function(self, device_mac)
                            return {}
                        end,
                    }

                    UIManager:_reset()

                    local mock_menu = {}

                    local device_info = {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        trusted = true,
                    }

                    instance.device_manager.devices_cache = {
                        ["00:11:22:33:44:55"] = {
                            name = "Test Device",
                            address = "00:11:22:33:44:55",
                            connected = true,
                            trusted = true,
                            paired = true,
                        },
                    }

                    -- Mock loadDevices to keep our test data
                    instance.device_manager.loadDevices = function(self) end

                    instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                    -- New dialog should have 4 button rows: Disconnect, Configure key bindings, Untrust, and Forget
                    local new_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                    assert.is_not_nil(new_dialog)
                    assert.is_not_nil(new_dialog.buttons)
                    assert.are.equal(4, #new_dialog.buttons)
                    assert.are.equal("Disconnect", new_dialog.buttons[1][1].text)
                    assert.are.equal("Configure key bindings", new_dialog.buttons[2][1].text)
                    assert.are.equal("Untrust", new_dialog.buttons[3][1].text)
                    assert.are.equal("Forget", new_dialog.buttons[4][1].text)
                end
            )

            it("should not show configure button when device is disconnected", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return {}
                    end,
                }

                UIManager:_reset()

                local mock_menu = {}

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                    trusted = true,
                }

                instance.device_manager.devices_cache = {
                    ["00:11:22:33:44:55"] = {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        trusted = true,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                -- New dialog should have 3 button rows: Connect, Untrust, and Forget (no configure when disconnected)
                local new_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(new_dialog)
                assert.is_not_nil(new_dialog.buttons)
                assert.are.equal(3, #new_dialog.buttons)
                assert.are.equal("Connect", new_dialog.buttons[1][1].text)
                assert.are.equal("Untrust", new_dialog.buttons[2][1].text)
                assert.are.equal("Forget", new_dialog.buttons[3][1].text)
            end)

            it("should handle device not found in paired devices", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local mock_menu = {}

                local device_info = {
                    name = "Missing Device",
                    address = "FF:FF:FF:FF:FF:FF",
                    connected = false,
                }

                instance.device_manager.devices_cache = {}

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                -- Old menu should be closed
                assert.are.equal(1, #UIManager._close_calls)
                -- No new menu should be shown (device not found)
                assert.are.equal(0, #UIManager._show_calls)
                -- device_options_menu should be nil
                assert.is_nil(instance.device_options_menu)
            end)

            it("should have callbacks that trigger recursive refresh when device is connected", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return {}
                    end,
                }

                UIManager:_reset()

                local mock_menu = {}

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                    trusted = true,
                }

                instance.device_manager.devices_cache = {
                    ["00:11:22:33:44:55"] = {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        trusted = true,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:refreshDeviceOptionsMenu(mock_menu, device_info)

                -- New dialog should have 4 button rows: Disconnect, Configure key bindings, Untrust, and Forget
                local new_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(new_dialog)
                assert.is_not_nil(new_dialog.buttons)
                assert.are.equal(4, #new_dialog.buttons)
                assert.are.equal("Disconnect", new_dialog.buttons[1][1].text)
                assert.is_not_nil(new_dialog.buttons[1][1].callback)
                assert.are.equal("Configure key bindings", new_dialog.buttons[2][1].text)
                assert.are.equal("Untrust", new_dialog.buttons[3][1].text)
                assert.are.equal("Forget", new_dialog.buttons[4][1].text)
            end)

            it("should call removeDevice when forget button is clicked", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return {}
                    end,
                }

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                    path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                -- Mock removeDevice to track if it was called
                local remove_device_called = false
                local original_removeDevice = instance.device_manager.removeDevice

                instance.device_manager.removeDevice = function(self, device, callback)
                    remove_device_called = true

                    if callback then
                        callback(device)
                    end

                    return true
                end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)
                assert.is_not_nil(dialog.buttons)

                -- Find the Forget button - should be in the last row
                local forget_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Forget" then
                        forget_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(forget_button)

                -- Click the forget button
                forget_button.callback()

                assert.is_true(remove_device_called)

                -- Restore original method
                instance.device_manager.removeDevice = original_removeDevice
            end)

            it("should show reset keybindings button when device has key bindings", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock key_bindings with device that has bindings
                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return { BTN_LEFT = "select_item" }
                    end,
                }

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                    trusted = true,
                }

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)
                assert.is_not_nil(dialog.buttons)

                -- Should have 5 buttons: Disconnect, Configure key bindings, Untrust, Reset key bindings, Forget
                assert.are.equal(5, #dialog.buttons)
                assert.are.equal("Disconnect", dialog.buttons[1][1].text)
                assert.are.equal("Configure key bindings", dialog.buttons[2][1].text)
                assert.are.equal("Untrust", dialog.buttons[3][1].text)
                assert.are.equal("Reset key bindings", dialog.buttons[4][1].text)
                assert.are.equal("Forget", dialog.buttons[5][1].text)
            end)

            it("should not show reset keybindings button when device has no key bindings", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock key_bindings with device that has no bindings
                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return {}
                    end,
                }

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                    trusted = true,
                }

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)
                assert.is_not_nil(dialog.buttons)

                -- Should have 4 buttons: Disconnect, Configure key bindings, Untrust, Forget (no reset button)
                assert.are.equal(4, #dialog.buttons)
                assert.are.equal("Disconnect", dialog.buttons[1][1].text)
                assert.are.equal("Configure key bindings", dialog.buttons[2][1].text)
                assert.are.equal("Untrust", dialog.buttons[3][1].text)
                assert.are.equal("Forget", dialog.buttons[4][1].text)
            end)

            it("should call clearDeviceBindings when reset keybindings button is clicked", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock clearDeviceBindings to track if it was called
                local clear_bindings_called = false
                local cleared_device_mac = nil

                instance.key_bindings = {
                    showConfigMenu = function() end,
                    getDeviceBindings = function(self, device_mac)
                        return { BTN_LEFT = "select_item" }
                    end,
                    clearDeviceBindings = function(self, device_mac)
                        clear_bindings_called = true
                        cleared_device_mac = device_mac
                    end,
                }

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = true,
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)

                -- Find the Reset key bindings button
                local reset_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Reset key bindings" then
                        reset_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(reset_button)

                -- Click the reset button - this should show a confirmation dialog
                reset_button.callback()

                -- Get the confirmation dialog
                local confirm_dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(confirm_dialog)
                assert.are.equal(
                    "Are you sure you want to reset all key bindings for this device?",
                    confirm_dialog.text
                )

                -- Confirm the reset
                confirm_dialog.ok_callback()

                assert.is_true(clear_bindings_called)
                assert.are.equal("00:11:22:33:44:55", cleared_device_mac)
            end)

            it("should show Trust button when device is not trusted", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                    trusted = false,
                    path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        trusted = false,
                        path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                    },
                }

                instance.device_manager.loadDevices = function(self) end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)
                assert.is_not_nil(dialog.buttons)

                -- Find the Trust button
                local trust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Trust" then
                        trust_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(trust_button)

                -- Untrust button should not be present
                local untrust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Untrust" then
                        untrust_button = row[1]
                        break
                    end
                end

                assert.is_nil(untrust_button)
            end)

            it("should show Untrust button when device is trusted", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                    trusted = true,
                    path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        trusted = true,
                        path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                    },
                }

                instance.device_manager.loadDevices = function(self) end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)
                assert.is_not_nil(dialog.buttons)

                -- Find the Untrust button
                local untrust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Untrust" then
                        untrust_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(untrust_button)

                -- Trust button should not be present
                local trust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Trust" then
                        trust_button = row[1]
                        break
                    end
                end

                assert.is_nil(trust_button)
            end)

            it("should call trustDevice when trust button is clicked", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                    trusted = false,
                    path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        trusted = false,
                        path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                    },
                }

                instance.device_manager.loadDevices = function(self) end

                local trust_device_called = false
                local original_trustDevice = instance.device_manager.trustDevice

                instance.device_manager.trustDevice = function(self, device)
                    trust_device_called = true

                    return true
                end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)

                -- Find and click the Trust button
                local trust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Trust" then
                        trust_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(trust_button)
                trust_button.callback()

                assert.is_true(trust_device_called)

                instance.device_manager.trustDevice = original_trustDevice
            end)

            it("should call untrustDevice when untrust button is clicked", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()

                local device_info = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    connected = false,
                    trusted = true,
                    path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                }

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        trusted = true,
                        path = "/org/bluez/hci0/dev_00_11_22_33_44_55",
                    },
                }

                instance.device_manager.loadDevices = function(self) end

                local untrust_device_called = false
                local original_untrustDevice = instance.device_manager.untrustDevice

                instance.device_manager.untrustDevice = function(self, device)
                    untrust_device_called = true

                    return true
                end

                instance:showDeviceOptionsMenu(device_info)

                local dialog = UIManager._shown_widgets[#UIManager._shown_widgets]
                assert.is_not_nil(dialog)

                -- Find and click the Untrust button
                local untrust_button = nil
                for _, row in ipairs(dialog.buttons) do
                    if row[1].text == "Untrust" then
                        untrust_button = row[1]
                        break
                    end
                end

                assert.is_not_nil(untrust_button)
                untrust_button.callback()

                assert.is_true(untrust_device_called)

                instance.device_manager.untrustDevice = original_untrustDevice
            end)
        end)

        describe("syncPairedDevicesToSettings", function()
            it("should sync paired devices to plugin settings", function()
                setMockPopenOutput("variant boolean true")

                local save_called = false
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function()
                        save_called = true
                    end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Device 1",
                        address = "00:11:22:33:44:55",
                        connected = true,
                        paired = true,
                    },
                    {
                        name = "Device 2",
                        address = "AA:BB:CC:DD:EE:FF",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:syncPairedDevicesToSettings()

                assert.is_true(save_called)
                assert.are.equal(2, #mock_plugin.settings.paired_devices)
                assert.are.equal("00:11:22:33:44:55", mock_plugin.settings.paired_devices[1].address)
                assert.are.equal("Device 1", mock_plugin.settings.paired_devices[1].name)
                assert.are.equal("AA:BB:CC:DD:EE:FF", mock_plugin.settings.paired_devices[2].address)
                assert.are.equal("Device 2", mock_plugin.settings.paired_devices[2].name)
            end)

            it("should not sync if Bluetooth not enabled", function()
                setMockPopenOutput("variant boolean false")

                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:syncPairedDevicesToSettings()

                assert.are.equal(0, #mock_plugin.settings.paired_devices)
            end)

            it("should not sync if plugin not provided", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:syncPairedDevicesToSettings()

                -- Should not crash, just return early
                assert.is_not_nil(instance)
            end)
        end)

        describe("auto-detection polling", function()
            it("should register D-Bus callbacks when setting is enabled and Bluetooth is on", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true

                -- Mock device list
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoDetectionPolling()

                -- Should have registered callback and set active flag
                assert.is_true(instance.is_auto_detection_active)
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should not register callbacks when setting is disabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = false

                UIManager:_reset()
                instance:startAutoDetectionPolling()

                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should not register duplicate callbacks when already running", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true

                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoDetectionPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                instance:startAutoDetectionPolling()

                -- Should not have registered additional callbacks (still registered once)
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should unregister callbacks when stopAutoDetectionPolling is called", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true

                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoDetectionPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                instance:stopAutoDetectionPolling()

                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                -- Should have cleared the active flag
                assert.is_false(instance.is_auto_detection_active)
            end)

            it("should auto-open input handler when device property changes to Connected", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                instance.is_startup_detection = false

                -- Register device for auto-detection
                instance.is_auto_detection_active = true

                -- Mock device list with connected device
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    return self.devices_cache[1]
                end

                UIManager:_reset()

                stubInputNodePresent(instance)

                local blocking_waits = 0
                instance.input_handler.waitForBluetoothInputDevice = function()
                    blocking_waits = blocking_waits + 1

                    return nil
                end

                -- Simulate D-Bus property change callback for auto-detection
                instance:onAutoDetectionPropertyChanged("00:11:22:33:44:55", { Connected = true })

                assert.is_not_nil(instance.input_handler:getIsolatedReader("00:11:22:33:44:55"))
                assert.are.equal("Test Device ready", UIManager._show_calls[#UIManager._show_calls].text)
                assert.are.equal(0, blocking_waits)
            end)

            it("should not block for a device without an input node and open it once the node exists", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = true
                instance:startAutoDetectionPolling()

                local device = {
                    address = "00:11:22:33:44:55",
                    name = "Test Device",
                    connected = true,
                    paired = true,
                }
                instance.device_manager.devices_cache = { [device.address] = device }
                instance.last_seen_rssi[device.address] = -50

                local node = nil
                instance.input_handler.findInputNodeForDevice = function()
                    return node
                end

                local blocking_waits = 0
                instance.input_handler.waitForBluetoothInputDevice = function()
                    blocking_waits = blocking_waits + 1

                    return nil
                end

                UIManager:_reset()
                instance:onAutoDetectionPropertyChanged(device.address, { Connected = true })

                -- Nothing has happened yet, and nothing has blocked
                assert.are.equal(0, blocking_waits)
                assert.is_nil(instance.input_handler:getIsolatedReader(device.address))
                assert.is_true(instance.is_auto_detection_active)
                assert.are.equal(-50, instance.last_seen_rssi[device.address])
                assert.are.equal(0, #UIManager._show_calls)

                -- The node appears; the next scheduled look opens it and the follow-up runs
                node = "/dev/input/event4"
                UIManager:executeScheduledTasks(1)

                assert.is_not_nil(instance.input_handler:getIsolatedReader(device.address))
                assert.are.equal("Test Device ready", UIManager._show_calls[#UIManager._show_calls].text)
                assert.is_false(instance.is_auto_detection_active)
                assert.is_nil(instance.last_seen_rssi[device.address])
                assert.are.equal(0, blocking_waits)
            end)

            it("should open nothing for a device that disconnects before its input node appears", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                instance:startAutoDetectionPolling()

                local device = {
                    address = "00:11:22:33:44:55",
                    name = "Test Device",
                    connected = true,
                    paired = true,
                }
                instance.device_manager.devices_cache = { [device.address] = device }
                instance.input_handler.findInputNodeForDevice = function()
                    return nil
                end

                local fallbacks = 0
                instance.input_handler._autoDetectInputDevice = function()
                    fallbacks = fallbacks + 1

                    return "/dev/input/event4"
                end

                UIManager:_reset()
                instance:onAutoDetectionPropertyChanged(device.address, { Connected = true })
                assert.is_not_nil(instance.input_handler.node_waits[device.address])

                -- The service takes the connection back, as it did in the log this fix is based on
                instance.device_manager:updateDeviceProperties(device.address, { Connected = false })
                UIManager:executeScheduledTasks(1)

                assert.is_nil(next(instance.input_handler.node_waits))
                assert.is_nil(instance.input_handler:getIsolatedReader(device.address))
                assert.are.equal(0, fallbacks)
                assert.are.equal(0, #UIManager._show_calls)
            end)

            it("should stop auto-detection after connection when setting is enabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = true
                instance.is_startup_detection = false

                -- Setup device as NOT connected initially so auto-detection can begin
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                -- When onDevicePropertyChanged queries the device, it will be connected
                instance.device_manager.getDeviceByAddress = function(self, address)
                    return {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    }
                end

                UIManager:_reset()

                stubInputNodePresent(instance)

                -- Start auto-detection (registers callbacks)
                instance:startAutoDetectionPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                -- Simulate D-Bus property change callback for auto-detection
                instance:onAutoDetectionPropertyChanged("00:11:22:33:44:55", { Connected = true })

                -- Auto-detection should have stopped (callbacks unregistered)
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should continue auto-detection after connection when setting is disabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = false
                instance.is_startup_detection = false

                -- Mock device list
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    return self.devices_cache[1]
                end

                UIManager:_reset()

                stubInputNodePresent(instance)

                instance:startAutoDetectionPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                -- Simulate D-Bus property change callback for auto-detection
                instance:onAutoDetectionPropertyChanged("00:11:22:33:44:55", { Connected = true })

                -- Callbacks should still be registered
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should start key bindings polling when device connects via property change", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                instance.is_startup_detection = false

                -- Register device for auto-detection
                instance.is_auto_detection_active = true

                -- Mock device list
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    return self.devices_cache[1]
                end

                UIManager:_reset()

                stubInputNodePresent(instance)

                -- Track key bindings polling
                local key_bindings_started = false
                instance.key_bindings = {
                    startPolling = function()
                        key_bindings_started = true
                    end,
                }

                -- Simulate D-Bus property change callback for auto-detection
                instance:onAutoDetectionPropertyChanged("00:11:22:33:44:55", { Connected = true })

                assert.is_true(key_bindings_started)
            end)

            it("should unregister callbacks when Bluetooth is turned off", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true

                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoDetectionPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                -- Stop auto-detection (called when Bluetooth is turned off)
                instance:stopAutoDetectionPolling()

                -- Callbacks should be unregistered
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it(
                "should not register callbacks when device is already connected and disable_auto_detection_after_connect is enabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = true

                    -- Simulate that a paired device is already connected via Bluetooth
                    instance.device_manager.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = true,
                            paired = true,
                            trusted = true,
                        },
                    }
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()

                    -- Callbacks should NOT have been registered
                    assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it(
                "should register callbacks when device is already connected but disable_auto_detection_after_connect is disabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = false

                    -- Simulate that a paired device is already connected via Bluetooth
                    instance.device_manager.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = true,
                            paired = true,
                            trusted = true,
                        },
                    }
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()

                    -- Callbacks SHOULD have been registered since disable_auto_detection_after_connect is false
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it(
                "should register callbacks when disable_auto_detection_after_connect is enabled but no device is connected",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = true

                    -- Paired device exists but is not connected
                    instance.device_manager.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                            trusted = true,
                        },
                    }
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()

                    -- Callbacks SHOULD have been registered since no device is connected yet
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it(
                "should register callbacks when disable_auto_detection_after_connect is enabled and no paired devices exist",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = true

                    -- No paired devices at all
                    instance.device_manager.devices_cache = {}
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()

                    -- Callbacks ARE registered even with no paired devices (filtering happens at callback level)
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )
        end)

        describe("device connection callbacks", function()
            it(
                "should stop auto-detection on device connect when disable_auto_detection_after_connect is enabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = true

                    -- Start with no connected devices so auto-detection can begin
                    instance.device_manager.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                            trusted = true,
                        },
                    }
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                    -- Simulate device connected callback
                    instance:onDeviceConnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                    -- Auto-detection should have stopped (callbacks unregistered)
                    assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it(
                "should not stop auto-detection on device connect when disable_auto_detection_after_connect is disabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = false

                    instance.device_manager.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                            trusted = true,
                        },
                    }
                    instance.device_manager.loadDevices = function(self) end

                    UIManager:_reset()
                    instance:startAutoDetectionPolling()
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))

                    -- Simulate device connected callback
                    instance:onDeviceConnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                    -- Auto-detection should still be running
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it("should restart auto-detection on device disconnect when last device disconnects", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = true

                -- No callbacks initially (was stopped after connection)
                instance.is_auto_detection_active = false

                -- Mock loadDevices to return no connected devices (last device disconnected)
                instance.device_manager.loadDevices = function(self)
                    self.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                            trusted = true,
                        },
                    }
                end

                UIManager:_reset()

                -- Simulate device disconnected callback
                instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                -- Auto-detection should have restarted (callbacks registered)
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should not restart auto-detection on device disconnect when other devices still connected", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = true

                -- No callbacks initially
                instance.is_auto_detection_active = false

                -- Set devices_cache directly to have one still-connected device
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device 1",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                    {
                        address = "AA:BB:CC:DD:EE:FF",
                        name = "Test Device 2",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }

                UIManager:_reset()

                -- Simulate device disconnected callback
                instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device 1" })

                -- Auto-detection should NOT have restarted (another device still connected)
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should not restart auto-detection on device disconnect when setting is disabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = false
                mock_plugin.settings.disable_auto_detection_after_connect = true

                instance.is_auto_detection_active = false

                instance.device_manager.loadDevices = function(self)
                    self.devices_cache = {}
                end

                UIManager:_reset()

                -- Simulate device disconnected callback
                instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                -- Auto-detection should NOT have started (setting disabled)
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it(
                "should not restart auto-detection on device disconnect when disable_auto_detection_after_connect is disabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = false

                    instance.is_auto_detection_active = false

                    instance.device_manager.loadDevices = function(self)
                        self.devices_cache = {}
                    end

                    UIManager:_reset()

                    -- Simulate device disconnected callback
                    instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                    -- Auto-detection should NOT have started (disable_auto_detection_after_connect is false)
                    assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it(
                "should restart auto-detection on input device close when last device disconnects unexpectedly",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()

                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = true

                    -- No callbacks initially (was stopped after connection)
                    instance.is_auto_detection_active = false

                    instance:initWithPlugin(mock_plugin)

                    instance.device_manager.getDevices = function(self)
                        return {
                            {
                                address = "00:11:22:33:44:55",
                                name = "Test Device",
                                connected = false,
                                paired = true,
                                trusted = true,
                            },
                        }
                    end

                    -- No callbacks initially (was stopped after connection)
                    instance.auto_detection_registered_devices = {}

                    -- No isolated readers remaining (last device disconnected)
                    instance.input_handler.isolated_readers = {}

                    UIManager:_reset()

                    -- Simulate input device closed callback (unexpected disconnect)
                    instance:onInputDeviceClosed("00:11:22:33:44:55", "/dev/input/event4")

                    -- Auto-detection should have restarted (callbacks registered)
                    assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )

            it("should not restart auto-detection on input device close when other devices still connected", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = true
                mock_plugin.settings.disable_auto_detection_after_connect = true

                -- No callbacks initially
                instance.is_auto_detection_active = false

                -- Another device still has an open reader
                instance.input_handler.isolated_readers = {
                    ["AA:BB:CC:DD:EE:FF"] = {
                        device_path = "/dev/input/event5",
                        reader = {},
                    },
                }

                UIManager:_reset()

                -- Simulate input device closed callback
                instance:onInputDeviceClosed("00:11:22:33:44:55", "/dev/input/event4")

                -- Auto-detection should NOT have restarted (another device still connected)
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it("should not restart auto-detection on input device close when setting is disabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_detection_polling = false
                mock_plugin.settings.disable_auto_detection_after_connect = true

                instance.is_auto_detection_active = false
                instance.input_handler.isolated_readers = {}

                UIManager:_reset()

                -- Simulate input device closed callback
                instance:onInputDeviceClosed("00:11:22:33:44:55", "/dev/input/event4")

                -- Auto-detection should NOT have started (setting disabled)
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
            end)

            it(
                "should not restart auto-detection on input device close when disable_auto_detection_after_connect is disabled",
                function()
                    setMockPopenOutput("variant boolean true")

                    local instance = KoboBluetooth.create()
                    instance:initWithPlugin(mock_plugin)
                    mock_plugin.settings.enable_auto_detection_polling = true
                    mock_plugin.settings.disable_auto_detection_after_connect = false

                    instance.is_auto_detection_active = false
                    instance.input_handler.isolated_readers = {}

                    UIManager:_reset()

                    -- Simulate input device closed callback
                    instance:onInputDeviceClosed("00:11:22:33:44:55", "/dev/input/event4")

                    -- Auto-detection should NOT have started (disable_auto_detection_after_connect is false)
                    assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_detection"))
                end
            )
        end)

        describe("toggleBluetooth", function()
            it("should turn on Bluetooth when currently off", function()
                setMockPopenOutput("variant boolean false")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOn
                local turn_on_called = false
                instance.turnBluetoothOn = function(self)
                    turn_on_called = true
                end

                instance:toggleBluetooth()

                -- Should have called turnBluetoothOn
                assert.is_true(turn_on_called)
            end)

            it("should turn off Bluetooth when currently on with popup by default", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOff
                local turn_off_called = false
                local captured_show_popup = nil
                instance.turnBluetoothOff = function(self, show_popup)
                    turn_off_called = true
                    captured_show_popup = show_popup
                end

                instance:toggleBluetooth()

                -- Should have called turnBluetoothOff with show_popup=true (default)
                assert.is_true(turn_off_called)
                assert.is_true(captured_show_popup)
            end)

            it("should turn off Bluetooth without popup when show_popup is false", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOff
                local turn_off_called = false
                local captured_show_popup = nil
                instance.turnBluetoothOff = function(self, show_popup)
                    turn_off_called = true
                    captured_show_popup = show_popup
                end

                instance:toggleBluetooth(false)

                -- Should have called turnBluetoothOff with show_popup=false
                assert.is_true(turn_off_called)
                assert.is_false(captured_show_popup)
            end)

            it("should turn off Bluetooth with popup when show_popup is true", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOff
                local turn_off_called = false
                local captured_show_popup = nil
                instance.turnBluetoothOff = function(self, show_popup)
                    turn_off_called = true
                    captured_show_popup = show_popup
                end

                instance:toggleBluetooth(true)

                -- Should have called turnBluetoothOff with show_popup=true
                assert.is_true(turn_off_called)
                assert.is_true(captured_show_popup)
            end)
        end)

        describe("registerDeviceWithDispatcher", function()
            it("should register device with dispatcher", function()
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local device = {
                    name = "Test Keyboard",
                    address = "00:11:22:33:44:55",
                }

                instance:registerDeviceWithDispatcher(device)

                local Dispatcher = require("dispatcher")
                local action_id = "bluetooth_connect_00_11_22_33_44_55"

                assert.is_not_nil(Dispatcher.registered_actions[action_id])
                assert.are.equal("ConnectToBluetoothDevice", Dispatcher.registered_actions[action_id].event)
                assert.are.equal("00:11:22:33:44:55", Dispatcher.registered_actions[action_id].arg)
            end)

            it("should use address as title if name is empty", function()
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local device = {
                    name = "",
                    address = "00:11:22:33:44:55",
                }

                instance:registerDeviceWithDispatcher(device)

                local Dispatcher = require("dispatcher")
                local action_id = "bluetooth_connect_00_11_22_33_44_55"

                assert.is_not_nil(Dispatcher.registered_actions[action_id])
            end)

            it("should not register twice", function()
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local device = {
                    name = "Test Keyboard",
                    address = "00:11:22:33:44:55",
                }

                instance:registerDeviceWithDispatcher(device)
                instance:registerDeviceWithDispatcher(device)

                local action_id = "bluetooth_connect_00_11_22_33_44_55"
                assert.is_true(instance.dispatcher_registered_devices[action_id])
            end)

            it("should not register if plugin not provided", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local device = {
                    name = "Test Keyboard",
                    address = "00:11:22:33:44:55",
                }

                instance:registerDeviceWithDispatcher(device)

                -- Should not crash, just return early
                assert.is_not_nil(instance)
            end)

            it("should not register if device is nil", function()
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:registerDeviceWithDispatcher(nil)

                -- Should not crash, just return early
                assert.is_not_nil(instance)
            end)
        end)

        describe("registerPairedDevicesWithDispatcher", function()
            it("should register all paired devices from settings", function()
                setMockPopenOutput("variant boolean false")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            { name = "Device 1", address = "00:11:22:33:44:55" },
                            { name = "Device 2", address = "AA:BB:CC:DD:EE:FF" },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:registerPairedDevicesWithDispatcher()

                assert.is_true(instance.dispatcher_registered_devices["bluetooth_connect_00_11_22_33_44_55"])
                assert.is_true(instance.dispatcher_registered_devices["bluetooth_connect_AA_BB_CC_DD_EE_FF"])
            end)

            it("should sync from Bluetooth if enabled", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    { name = "BT Device", address = "11:22:33:44:55:66", paired = true },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                instance:registerPairedDevicesWithDispatcher()

                assert.are.equal(1, #mock_plugin.settings.paired_devices)
                assert.is_true(instance.dispatcher_registered_devices["bluetooth_connect_11_22_33_44_55_66"])
            end)

            it("should not register if plugin not provided", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:registerPairedDevicesWithDispatcher()

                -- Should not crash, just return early
                assert.is_not_nil(instance)
            end)

            it("should not register if no paired devices", function()
                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:registerPairedDevicesWithDispatcher()

                -- Should return early without crashing
                assert.is_not_nil(instance)
            end)
        end)

        describe("connectToDevice", function()
            it("should connect to a paired device", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                local connect_called = false
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    connect_called = true
                    assert.are.equal("00:11:22:33:44:55", device_info.address)
                    return true
                end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_true(result)
                assert.is_true(connect_called)
            end)

            it("should turn on Bluetooth if disabled", function()
                setMockPopenOutput("variant boolean false")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                    },
                }

                local turn_on_called = false
                local orig_turnBluetoothOn = instance.turnBluetoothOn
                instance.turnBluetoothOn = function(self)
                    turn_on_called = true
                    -- Simulate Bluetooth becoming enabled before invoking original implementation
                    setMockPopenOutput("variant boolean true")
                    return orig_turnBluetoothOn(self)
                end

                instance:connectToDevice("00:11:22:33:44:55")

                assert.is_true(turn_on_called)
            end)

            it("should return false if no address provided", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local result = instance:connectToDevice(nil)

                assert.is_false(result)
            end)

            it("should return false if device manager not available", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.device_manager = nil

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_false(result)
            end)

            it("should return false if plugin not initialized", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.plugin = nil

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_false(result)
            end)

            it("should return false if device not in paired list", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {}

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_false(result)
                -- Should show connecting message and then error message
                assert.are.equal(2, #UIManager._show_calls)
            end)

            it("should return false if device already connected", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_false(result)
                -- Should show connecting message and then error message
                assert.are.equal(2, #UIManager._show_calls)
            end)

            it("should call input handler on successful connection", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                local input_handler_called = false
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    on_success(device_info)
                end

                instance.input_handler.openIsolatedInputDevice = function(self, dev, show_ui, save_config)
                    input_handler_called = true
                    assert.is_false(show_ui)
                    assert.is_true(save_config)
                end

                instance:connectToDevice("00:11:22:33:44:55")

                assert.is_true(input_handler_called)
            end)

            -- The implementation module holds the shared wifi_borrowed flag
            local function wifiBorrowed()
                return require("src/kobo_bluetooth").wifi_borrowed
            end

            -- The WMT control files WmtPower writes, recorded per test
            local wmt_files = helper.createWmtFileMocker()

            before_each(function()
                wmt_files.install()
            end)

            after_each(function()
                wmt_files.uninstall()
            end)

            -- Sets up test instance with WiFi state and paired devices for testing the WiFi power handling
            -- @param wifi_initially_on boolean: Initial WiFi state
            -- @param mock_paired_devices table: List of paired device entries
            -- @param device_connected boolean|nil: Connection state for first device (nil to skip)
            -- @return instance KoboBluetooth: Test instance
            -- @return NetworkMgr table: NetworkMgr mock for assertions
            local function setupWifiRestorationTest(wifi_initially_on, mock_paired_devices, device_connected)
                local NetworkMgr = require("ui/network/manager")
                NetworkMgr:_reset()
                NetworkMgr:_setWifiState(wifi_initially_on)
                clearExecutedCommands()
                -- The enable subprocess has not run the fallback chip power-on
                require("libs/libkoreader-lfs")._setFileState(WmtPower.POWERED_MARKER, { exists = false })

                mock_plugin = {
                    settings = {
                        paired_devices = mock_paired_devices or {},
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = mock_paired_devices or {}
                if device_connected ~= nil and #(mock_paired_devices or {}) > 0 then
                    instance.device_manager.devices_cache[1].connected = device_connected
                end

                instance.device_manager.loadDevices = function(self) end

                return instance, NetworkMgr
            end

            it("should release the WiFi hold when it was off before successful connection", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance = setupWifiRestorationTest(false, { test_device }, false)

                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    on_success(device_info)
                    return true
                end

                -- First call to connectToDevice with BT off returns true (async started)
                -- The callback will call connectToDevice again, which should succeed
                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_true(result)
                -- Execute all scheduled callbacks to simulate async completion
                UIManager:executeScheduledTasks()

                -- On() powered the chip itself: no handshake, nothing to switch off
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)

            it("should not touch WiFi when it was already on before connection", function()
                setMockPopenOutput("variant boolean true")

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance, NetworkMgr = setupWifiRestorationTest(true, { test_device }, false)

                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    on_success(device_info)
                    return true
                end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                assert.is_true(result)
                -- The chip was never touched
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_true(NetworkMgr:isWifiOn())
            end)

            it("should power the WiFi function off again when Bluetooth fails to turn on", function()
                setMockPopenOutput("variant boolean false")
                setMockExecuteResult(1) -- Make BT commands fail

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance = setupWifiRestorationTest(false, { test_device }, false)

                local result = instance:connectToDevice("00:11:22:33:44:55")

                -- The subprocess fell back to the chip power-on: the marker exists
                require("libs/libkoreader-lfs")._setFileState(WmtPower.POWERED_MARKER, {
                    exists = true,
                    attributes = { mode = "file" },
                })

                -- Execute scheduled tasks with enough iterations for the polling timeout (80 polls)
                UIManager:executeScheduledTasks(90)

                -- With async pattern, initial call returns true (async operation started)
                assert.is_true(result)
                -- BT failed: the fallback handshake ran, and the chip was powered off again
                assert.are.equal(1, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(1, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)

            it("should release the WiFi hold when device not found in paired list", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local instance = setupWifiRestorationTest(false, {}, nil)

                local result = instance:connectToDevice("00:11:22:33:44:55")

                -- Execute scheduled tasks
                UIManager:executeScheduledTasks()

                -- Initial call returns true (async started), callback will fail but that's internal
                assert.is_true(result)
                -- On() powered the chip itself: no handshake, nothing to switch off
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)

            it("should release the WiFi hold when device already connected", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance = setupWifiRestorationTest(false, { test_device }, true)

                local result = instance:connectToDevice("00:11:22:33:44:55")

                -- Execute scheduled tasks
                UIManager:executeScheduledTasks()

                -- Initial call returns true (async started), callback will fail but that's internal
                assert.is_true(result)
                -- On() powered the chip itself: no handshake, nothing to switch off
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)

            it("should release the WiFi hold when connectDevice fails", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance = setupWifiRestorationTest(false, { test_device }, false)

                -- Mock connectDevice to simulate a connection failure
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    -- Connection fails - don't call on_success callback
                    return false
                end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                -- Execute scheduled tasks
                UIManager:executeScheduledTasks()

                -- Initial call returns true (async started), callback will fail but that's internal
                assert.is_true(result)
                -- On() powered the chip itself: no handshake, nothing to switch off
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)

            it("should return true when connection succeeds and release the WiFi hold", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance = setupWifiRestorationTest(false, { test_device }, false)

                -- Mock connectDevice to simulate a successful connection
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    on_success(device_info)
                    return true
                end

                local result = instance:connectToDevice("00:11:22:33:44:55")

                -- Execute all scheduled callbacks to simulate async completion
                UIManager:executeScheduledTasks()

                -- Connection should succeed and the chip be released
                assert.is_true(result)
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "1"))
                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.is_false(wifiBorrowed())
            end)
            it("should leave the WiFi function on when another connection started meanwhile", function()
                setMockPopenOutput("variant boolean false") -- Bluetooth is off initially
                setMockExecuteResult(0) -- BT commands will succeed

                local test_device = {
                    name = "Test Device",
                    address = "00:11:22:33:44:55",
                    paired = true,
                }
                local instance, NetworkMgr = setupWifiRestorationTest(false, { test_device }, false)

                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    on_success(device_info)
                    return true
                end

                local result = instance:connectToDevice("00:11:22:33:44:55")
                assert.is_true(result)
                assert.is_true(wifiBorrowed())

                -- The subprocess fell back to the chip power-on, and someone started a
                -- Wi-Fi connection through NetworkMgr while Bluetooth was coming up
                require("libs/libkoreader-lfs")._setFileState(WmtPower.POWERED_MARKER, {
                    exists = true,
                    attributes = { mode = "file" },
                })
                NetworkMgr.pending_connection = true
                UIManager:executeScheduledTasks()

                assert.are.equal(0, wmt_files.count(WmtPower.WIFI_CONTROL_DEVICE, "0"))
                assert.are.equal(0, #NetworkMgr._turn_off_wifi_calls)
                assert.is_false(wifiBorrowed())

                NetworkMgr:_reset()
            end)
        end)

        describe("onConnectToBluetoothDevice", function()
            it("should call connectToDevice with device address and return true", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                        paired = true,
                    },
                }

                -- Mock loadDevices to keep our test data
                instance.device_manager.loadDevices = function(self) end

                local connect_called = false
                local captured_address = nil
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    connect_called = true
                    captured_address = device_info.address
                end

                local result = instance:onConnectToBluetoothDevice("00:11:22:33:44:55")

                assert.is_true(result)
                assert.is_true(connect_called)
                assert.are.equal("00:11:22:33:44:55", captured_address)
            end)
        end)

        describe("onBluetoothAction", function()
            it("should call turnBluetoothOn when action_id is 'enable'", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOn
                local turn_on_called = false
                instance.turnBluetoothOn = function(self)
                    turn_on_called = true
                end

                instance:onBluetoothAction("enable")

                -- Should have called turnBluetoothOn
                assert.is_true(turn_on_called)
            end)

            it("should call turnBluetoothOff with popup when action_id is 'disable'", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock turnBluetoothOff
                local turn_off_called = false
                local captured_show_popup = nil
                instance.turnBluetoothOff = function(self, show_popup)
                    turn_off_called = true
                    captured_show_popup = show_popup
                end

                instance:onBluetoothAction("disable")

                -- Should have called turnBluetoothOff(true)
                assert.is_true(turn_off_called)
                assert.is_true(captured_show_popup)
            end)

            it("should call toggleBluetooth with popup when action_id is 'toggle'", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock toggleBluetooth
                local toggle_called = false
                local captured_show_popup = nil
                instance.toggleBluetooth = function(self, show_popup)
                    toggle_called = true
                    captured_show_popup = show_popup
                end

                instance:onBluetoothAction("toggle")

                -- Should have called toggleBluetooth(true)
                assert.is_true(toggle_called)
                assert.is_true(captured_show_popup)
            end)

            it("should call scanAndShowDevices when action_id is 'scan'", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock scanAndShowDevices
                local scan_called = false
                instance.scanAndShowDevices = function(self)
                    scan_called = true
                end

                instance:onBluetoothAction("scan")

                assert.is_true(scan_called)
            end)

            it("should do nothing when action_id is unknown", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Mock all methods to track if they get called
                local turn_on_called = false
                local turn_off_called = false
                local toggle_called = false
                local scan_called = false

                instance.turnBluetoothOn = function(self)
                    turn_on_called = true
                end
                instance.turnBluetoothOff = function(self, show_popup)
                    turn_off_called = true
                end
                instance.toggleBluetooth = function(self, show_popup)
                    toggle_called = true
                end
                instance.scanAndShowDevices = function(self)
                    scan_called = true
                end

                -- Should not crash or call any methods
                instance:onBluetoothAction("unknown_action")

                assert.is_false(turn_on_called)
                assert.is_false(turn_off_called)
                assert.is_false(toggle_called)
                assert.is_false(scan_called)
            end)
        end)

        describe("onConnectedPropertyChanged", function()
            it("should open input device when Connected becomes true", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Name"
            variant string "Test Device"
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- initWithPlugin auto-opened the connected device; a device with an open
                -- input reader is not opened again on the Connected signal
                instance.input_handler:closeAllIsolatedInputDevices()

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- Register device for auto-detection
                instance.is_auto_detection_active = true

                local open_called = false
                local open_device = nil
                instance.input_handler.openIsolatedInputDeviceWhenPresent = function(self, device)
                    open_called = true
                    open_device = device
                end

                instance:onConnectedPropertyChanged("00:11:22:33:44:55", true)

                assert.is_true(open_called)
                assert.are.equal("00:11:22:33:44:55", open_device.address)
            end)
        end)

        describe("registerBluetoothActionsWithDispatcher", function()
            it("should register all Bluetooth actions with dispatcher", function()
                local Dispatcher = require("dispatcher")
                Dispatcher.registered_actions = {}

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance:registerBluetoothActionsWithDispatcher()
                -- Verify all actions are registered
                assert.is_not_nil(Dispatcher.registered_actions["enable"])
                assert.are.equal("BluetoothAction", Dispatcher.registered_actions["enable"].event)
                assert.are.equal("enable", Dispatcher.registered_actions["enable"].arg)

                assert.is_not_nil(Dispatcher.registered_actions["disable"])
                assert.are.equal("BluetoothAction", Dispatcher.registered_actions["disable"].event)
                assert.are.equal("disable", Dispatcher.registered_actions["disable"].arg)

                assert.is_not_nil(Dispatcher.registered_actions["toggle"])
                assert.are.equal("BluetoothAction", Dispatcher.registered_actions["toggle"].event)
                assert.are.equal("toggle", Dispatcher.registered_actions["toggle"].arg)

                assert.is_not_nil(Dispatcher.registered_actions["scan"])
                assert.are.equal("BluetoothAction", Dispatcher.registered_actions["scan"].event)
                assert.are.equal("scan", Dispatcher.registered_actions["scan"].arg)

                -- Verify last action has separator
                assert.is_true(Dispatcher.registered_actions["scan"].separator)
            end)
        end)

        describe("stopAutoConnectPolling", function()
            it("should unregister devices and stop discovery", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Simulate active auto-connect with registered device
                instance.is_auto_connect_active = true
                instance.last_seen_rssi["00:11:22:33:44:55"] = -50
                instance.is_discovery_active = true

                clearExecutedCommands()

                instance:stopAutoConnectPolling()

                -- Devices should be unregistered
                assert.is_false(instance.is_auto_connect_active)
                assert.is_nil(instance.last_seen_rssi["00:11:22:33:44:55"])

                -- Discovery should be stopped
                local commands = getExecutedCommands()
                assert.are.equal(1, #commands)
                assert.truthy(commands[1]:match("StopDiscovery"))
            end)

            it("should clear is_discovery_active flag", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.is_discovery_active = true
                instance.is_auto_connect_active = true

                instance:stopAutoConnectPolling()

                assert.is_false(instance.is_discovery_active)
            end)

            it("should handle being called when no poll is running", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.auto_connect_poll_task = nil

                -- Should not error
                instance:stopAutoConnectPolling()

                assert.is_nil(instance.auto_connect_poll_task)
            end)

            it("should not stop discovery when no poll task exists", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.auto_connect_poll_task = nil
                clearExecutedCommands()

                instance:stopAutoConnectPolling()

                -- No commands should be executed
                local commands = getExecutedCommands()
                assert.are.equal(0, #commands)
            end)
        end)

        describe("connectToDevice show_notification parameter", function()
            it("should show notification by default", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    return true
                end

                UIManager:_reset()

                instance:connectToDevice("00:11:22:33:44:55")

                -- Should have shown a connecting message
                assert.is_true(#UIManager._show_calls > 0)
            end)

            it("should not show notification when show_notification is false", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    return true
                end

                UIManager:_reset()

                instance:connectToDevice("00:11:22:33:44:55", false)

                -- Should not have shown any messages
                assert.are.equal(0, #UIManager._show_calls)
            end)

            it("should show notification when show_notification is true", function()
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        paired_devices = {
                            {
                                name = "Test Device",
                                address = "00:11:22:33:44:55",
                            },
                        },
                    },
                    saveSettings = function() end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                instance.device_manager.devices_cache = {
                    {
                        name = "Test Device",
                        address = "00:11:22:33:44:55",
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.connectDevice = function(self, device_info, on_success)
                    return true
                end

                UIManager:_reset()

                instance:connectToDevice("00:11:22:33:44:55", true)

                -- Should have shown a connecting message
                assert.is_true(#UIManager._show_calls > 0)
            end)

            it("should store RSSI when device disconnects to prevent immediate reconnection", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -55
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_auto_connect_active = true

                -- Simulate disconnect event via calling _handleDisconnection directly
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                        rssi = -55,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end
                instance:_handleDisconnection("00:11:22:33:44:55")

                -- Should have stored the current RSSI
                assert.are.equal(-55, instance.last_seen_rssi["00:11:22:33:44:55"])
            end)
        end)

        describe("startAutoConnectPolling", function()
            it("should not start if setting is disabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = false

                UIManager:_reset()
                instance:startAutoConnectPolling()

                assert.is_nil(instance.auto_connect_poll_task)
                assert.are.equal(0, #UIManager._scheduled_tasks)
            end)

            it("should not start if plugin is nil", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.plugin = nil

                UIManager:_reset()
                instance:startAutoConnectPolling()

                assert.is_nil(instance.auto_connect_poll_task)
            end)

            it("should not start if device_manager is nil", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                instance.device_manager = nil

                UIManager:_reset()
                instance:startAutoConnectPolling()

                assert.is_nil(instance.auto_connect_poll_task)
            end)

            it("should not start if already running", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance.device_manager.devices_cache = {}
                instance.device_manager.loadDevices = function(self) end

                -- Simulate already running
                instance.is_discovery_active = true

                UIManager:_reset()
                clearExecutedCommands()
                instance:startAutoConnectPolling()

                -- Should not have started discovery again
                local commands = getExecutedCommands()
                local discovery_commands = 0

                for _, cmd in ipairs(commands) do
                    if cmd:match("StartDiscovery") then
                        discovery_commands = discovery_commands + 1
                    end
                end

                assert.are.equal(0, discovery_commands)
            end)

            it("should skip if device already connected and disable_after_connect is enabled", function()
                setMockPopenOutput("variant boolean true")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoConnectPolling()

                assert.is_nil(instance.auto_connect_poll_task)
                assert.are.equal(0, #UIManager._scheduled_tasks)
            end)

            it("should start discovery when starting polling", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance.device_manager.devices_cache = {}
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                clearExecutedCommands()
                instance:startAutoConnectPolling()

                local commands = getExecutedCommands()
                local found_start_discovery = false

                for _, cmd in ipairs(commands) do
                    if cmd:match("StartDiscovery") then
                        found_start_discovery = true
                        break
                    end
                end

                assert.is_true(found_start_discovery)
            end)
        end)

        describe("auto-connect menu items", function()
            it("should have auto-connect submenu under Settings", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local menu_items = {}
                instance:addToMainMenu(menu_items)

                assert.is_not_nil(menu_items.bluetooth)
                assert.is_not_nil(menu_items.bluetooth.sub_item_table)

                -- Find Settings submenu
                local settings_item = nil

                for _, item in ipairs(menu_items.bluetooth.sub_item_table) do
                    if item.text == "Settings" then
                        settings_item = item
                        break
                    end
                end

                assert.is_not_nil(settings_item)
                assert.is_not_nil(settings_item.sub_item_table)

                -- Find Auto-connect submenu
                local auto_connect_item = nil

                for _, item in ipairs(settings_item.sub_item_table) do
                    if item.text == "Auto-connect" then
                        auto_connect_item = item
                        break
                    end
                end

                assert.is_not_nil(auto_connect_item)
                assert.is_not_nil(auto_connect_item.sub_item_table)
                assert.are.equal(2, #auto_connect_item.sub_item_table)
            end)

            it("should toggle enable_auto_connect_polling setting", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = false

                local menu_items = {}
                instance:addToMainMenu(menu_items)

                -- Find the auto-connect enable item
                local settings_item = nil

                for _, item in ipairs(menu_items.bluetooth.sub_item_table) do
                    if item.text == "Settings" then
                        settings_item = item
                        break
                    end
                end

                local auto_connect_item = nil

                for _, item in ipairs(settings_item.sub_item_table) do
                    if item.text == "Auto-connect" then
                        auto_connect_item = item
                        break
                    end
                end

                local enable_item = auto_connect_item.sub_item_table[1]

                assert.is_false(enable_item.checked_func())

                -- Toggle it
                enable_item.callback()

                assert.is_true(mock_plugin.settings.enable_auto_connect_polling)
                assert.is_true(enable_item.checked_func())
            end)

            it("should toggle disable_auto_connect_after_connect setting", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                local menu_items = {}
                instance:addToMainMenu(menu_items)

                -- Find the auto-connect stop after connect item
                local settings_item = nil

                for _, item in ipairs(menu_items.bluetooth.sub_item_table) do
                    if item.text == "Settings" then
                        settings_item = item
                        break
                    end
                end

                local auto_connect_item = nil

                for _, item in ipairs(settings_item.sub_item_table) do
                    if item.text == "Auto-connect" then
                        auto_connect_item = item
                        break
                    end
                end

                local stop_item = auto_connect_item.sub_item_table[2]

                assert.is_true(stop_item.checked_func())

                -- Toggle it
                stop_item.callback()

                assert.is_false(mock_plugin.settings.disable_auto_connect_after_connect)
                assert.is_false(stop_item.checked_func())
            end)
        end)

        describe("discovery state tracking", function()
            it("should set is_discovery_active when starting auto-connect polling", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance.device_manager.devices_cache = {}
                instance.device_manager.loadDevices = function(self) end

                assert.is_false(instance.is_discovery_active)

                UIManager:_reset()
                instance:startAutoConnectPolling()

                assert.is_true(instance.is_discovery_active)
            end)

            it("should clear is_discovery_active when stopping auto-connect polling", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance.device_manager.devices_cache = {}
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:startAutoConnectPolling()
                assert.is_true(instance.is_discovery_active)

                instance:stopAutoConnectPolling()

                assert.is_false(instance.is_discovery_active)
            end)

            it("should skip starting new scan when discovery is already active", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_discovery_active = true

                local scan_called = false
                instance.device_manager.scanForDevices = function(self, duration, callback)
                    scan_called = true
                end

                instance:scanAndShowDevices()

                assert.is_false(scan_called)
            end)

            it("should start scan when discovery is not active", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_discovery_active = false

                local scan_called = false
                instance.device_manager.scanForDevices = function(self, duration, callback)
                    scan_called = true
                end

                local show_discovered_called = false
                instance.showDiscoveredDevices = function(self)
                    show_discovered_called = true
                end

                instance:scanAndShowDevices()

                assert.is_true(scan_called)
                assert.is_false(show_discovered_called)
            end)
        end)

        describe("auto-resume after wake", function()
            it("should have auto-resume menu item with checked_func", function()
                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                local settings_menu = menu_items.bluetooth.sub_item_table[4]
                assert.are.equal("Settings", settings_menu.text)
                assert.is_not_nil(settings_menu.sub_item_table)

                local auto_resume_item = settings_menu.sub_item_table[1]
                assert.are.equal("Auto-resume after wake", auto_resume_item.text)
                assert.is_function(auto_resume_item.checked_func)
            end)

            it("should toggle auto-resume setting when menu item is clicked", function()
                local save_settings_calls = 0
                local test_plugin = {
                    settings = { enable_bluetooth_auto_resume = false },
                    saveSettings = function()
                        save_settings_calls = save_settings_calls + 1
                    end,
                }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(test_plugin)
                local menu_items = {}

                instance:addToMainMenu(menu_items)

                local settings_menu = menu_items.bluetooth.sub_item_table[4]
                local auto_resume_item = settings_menu.sub_item_table[1]

                auto_resume_item.callback()

                assert.is_true(test_plugin.settings.enable_bluetooth_auto_resume)
                assert.are.equal(2, save_settings_calls)
            end)
        end)

        describe("onRssiPropertyChanged", function()
            it("should do nothing if RSSI is nil", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local connect_called = false
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_called = true
                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = nil })

                assert.is_false(connect_called)
            end)

            it("should do nothing if RSSI is -127 (out of range)", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local connect_called = false
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_called = true
                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -127 })

                assert.is_false(connect_called)
            end)

            it("should do nothing if device is already connected", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local connect_called = false
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_called = true
                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })

                assert.is_false(connect_called)
            end)

            it("should do nothing if device is not paired", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean false
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                local connect_called = false
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_called = true
                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })

                assert.is_false(connect_called)
            end)

            it("should connect to nearby paired device that is not connected", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Name"
            variant string "Test Device"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- Register device for auto-connect
                instance.is_auto_connect_active = true

                local background_address = nil
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    background_address = device.address

                    return true
                end

                local blocking_connects = 0
                instance.device_manager.connectDevice = function()
                    blocking_connects = blocking_connects + 1

                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })

                assert.are.equal("00:11:22:33:44:55", background_address)
                assert.are.equal(0, blocking_connects)
            end)

            it("should not connect if RSSI has not changed from last seen value", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- Register device for auto-connect
                instance.is_auto_connect_active = true

                local connect_count = 0
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_count = connect_count + 1

                    return true
                end

                -- First RSSI change should trigger connection
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })
                assert.are.equal(1, connect_count)

                -- Once that attempt has had its time, only the unchanged reading holds a second one back
                instance.direct_connect_last_attempt_time = 0

                -- Same RSSI should not trigger another connection
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })
                assert.are.equal(1, connect_count)
            end)

            it("should connect if RSSI has changed from last seen value", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- Register device for auto-connect
                instance.is_auto_connect_active = true

                local connect_count = 0
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_count = connect_count + 1

                    return true
                end

                -- First RSSI change
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })
                assert.are.equal(1, connect_count)

                -- The first attempt has had its time
                instance.direct_connect_last_attempt_time = 0

                -- Different RSSI should trigger another connection
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -45 })
                assert.are.equal(2, connect_count)
            end)

            it("should reset is_startup_auto_connect flag", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -50
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_startup_auto_connect = true

                -- Register device for auto-connect
                instance.is_auto_connect_active = true

                instance.device_manager.connectDeviceInBackground = function(self, device)
                    return true
                end

                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })

                assert.is_false(instance.is_startup_auto_connect)
            end)

            it("should clear last seen RSSI when device connects", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                -- initWithPlugin auto-opened the connected device; a device with an open
                -- input reader is not opened again on the Connected signal
                instance.input_handler:closeAllIsolatedInputDevices()

                -- Set a last seen RSSI
                instance.last_seen_rssi["00:11:22:33:44:55"] = -50

                -- Mock device
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        connected = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    return self.devices_cache[1]
                end

                stubInputNodePresent(instance)

                instance.is_auto_detection_active = true
                instance:onConnectedPropertyChanged("00:11:22:33:44:55", true)

                -- Last seen RSSI should be cleared
                assert.is_nil(instance.last_seen_rssi["00:11:22:33:44:55"])
            end)

            it("should clear last seen RSSI when auto-connect is stopped", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance:startAutoConnectPolling()
                instance.last_seen_rssi["00:11:22:33:44:55"] = -50

                instance:stopAutoConnectPolling()

                -- Last seen RSSI should be cleared
                assert.is_nil(instance.last_seen_rssi["00:11:22:33:44:55"])
            end)

            it("should not attempt reconnection when RSSI is same as disconnect value", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -55
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_auto_connect_active = true

                -- Simulate disconnect event (stores RSSI -55) by calling _handleDisconnection directly
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                        rssi = -55,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end
                instance:_handleDisconnection("00:11:22:33:44:55")

                local connect_count = 0
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_count = connect_count + 1

                    return true
                end

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- RSSI update with same value should not trigger connection
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -55 })
                assert.are.equal(0, connect_count)
            end)

            it("should attempt reconnection when RSSI changes from disconnect value", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
         dict entry(
            string "Connected"
            variant boolean false
         )
         dict entry(
            string "RSSI"
            variant int16 -55
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.is_auto_connect_active = true

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                -- Simulate disconnect event (stores RSSI -55) by calling _handleDisconnection directly
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                        connected = false,
                        rssi = -55,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end
                instance:_handleDisconnection("00:11:22:33:44:55")

                local connect_count = 0
                instance.device_manager.connectDeviceInBackground = function(self, device)
                    connect_count = connect_count + 1

                    return true
                end

                -- RSSI update with different value should trigger connection
                instance:onRssiPropertyChanged("00:11:22:33:44:55", { RSSI = -50 })
                assert.are.equal(1, connect_count)
            end)
        end)

        describe("auto-connect via D-Bus monitoring", function()
            it("should register callbacks for paired devices", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                UIManager:_reset()
                instance:startAutoConnectPolling()

                -- Should have registered callback for the paired device
                assert.is_true(instance.is_auto_connect_active)
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should start discovery when auto-connect is enabled", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)
                clearExecutedCommands()

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                UIManager:_reset()
                instance:startAutoConnectPolling()

                -- Should have started discovery
                local commands = getExecutedCommands()
                local found_start_discovery = false

                for _, cmd in ipairs(commands) do
                    if cmd:match("StartDiscovery") then
                        found_start_discovery = true
                        break
                    end
                end

                assert.is_true(found_start_discovery)
                assert.is_true(instance.is_discovery_active)
            end)

            it("should stop auto-connect on device connect when setting enabled", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                UIManager:_reset()
                instance:startAutoConnectPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))

                clearExecutedCommands()

                -- Simulate device connected via onConnectedPropertyChanged
                -- Auto-connect is already active from startAutoConnectPolling

                -- Need to add device to paired_devices for getDeviceByAddress to work
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        connected = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end
                instance.device_manager.getDeviceByAddress = function(self, address)
                    for _, dev in ipairs(self.devices_cache) do
                        if dev.address == address then
                            return dev
                        end
                    end
                    return nil
                end

                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
      ]
   )
]])
                stubInputNodePresent(instance)
                instance:onConnectedPropertyChanged("00:11:22:33:44:55", true)

                -- Auto-connect should have stopped
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
                assert.is_false(instance.is_discovery_active)
            end)

            it("should not stop auto-connect on device connect when setting disabled", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = false

                UIManager:_reset()
                instance:startAutoConnectPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))

                -- Simulate device connected via onConnectedPropertyChanged
                instance.is_auto_detection_active = true
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Connected"
            variant boolean true
         )
      ]
   )
]])
                stubInputNodePresent(instance)
                instance:onConnectedPropertyChanged("00:11:22:33:44:55", true)

                -- Auto-connect should still be running
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should restart auto-connect on device disconnect when last device disconnects", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                -- No callbacks registered initially (was stopped after connection)
                instance.is_auto_connect_active = false

                -- Mock loadDevices to return no connected devices
                instance.device_manager.loadDevices = function(self)
                    self.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                            trusted = true,
                        },
                    }
                end

                UIManager:_reset()

                -- Simulate device disconnected callback
                instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device" })

                -- Auto-connect should have restarted
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should not restart auto-connect if another device still connected", function()
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                instance.is_auto_connect_active = false

                -- Set devices_cache directly to have one still-connected device
                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device 1",
                        connected = false,
                        paired = true,
                        trusted = true,
                    },
                    {
                        address = "AA:BB:CC:DD:EE:FF",
                        name = "Test Device 2",
                        connected = true,
                        paired = true,
                        trusted = true,
                    },
                }

                UIManager:_reset()

                -- Simulate device disconnected callback
                instance:onDeviceDisconnected({ address = "00:11:22:33:44:55", name = "Test Device 1" })

                -- Auto-connect should NOT have restarted
                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should restart auto-connect on input device close when last device closes", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = true

                instance.is_auto_connect_active = false

                -- No isolated readers remaining
                instance.input_handler.isolated_readers = {}

                instance.device_manager.loadDevices = function(self)
                    self.devices_cache = {
                        {
                            address = "00:11:22:33:44:55",
                            name = "Test Device",
                            connected = false,
                            paired = true,
                        },
                    }
                end

                UIManager:_reset()

                -- Simulate input device closed callback
                instance:onInputDeviceClosed("00:11:22:33:44:55", "/dev/input/event4")

                -- Auto-connect should have restarted
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)
        end)

        describe("auto-connect Bluetooth on/off integration", function()
            it("should start auto-connect monitoring when Bluetooth turned on", function()
                setMockExecuteResult(0)
                setMockPopenOutput("variant boolean false")

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true

                instance.device_manager.devices_cache = {
                    {
                        address = "00:11:22:33:44:55",
                        name = "Test Device",
                        paired = true,
                    },
                }
                instance.device_manager.loadDevices = function(self) end

                UIManager:_reset()
                instance:turnBluetoothOn()

                -- Simulate Bluetooth becoming enabled
                setMockPopenOutput("variant boolean true")

                -- Execute scheduled tasks to complete async Bluetooth enable
                UIManager:executeScheduledTasks()

                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should stop auto-connect monitoring when Bluetooth turned off", function()
                setMockExecuteResult(0)
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                mock_plugin.settings.enable_auto_connect_polling = true
                instance.bluetooth_standby_prevented = true

                -- Start monitoring first
                UIManager:_reset()
                instance:startAutoConnectPolling()
                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))

                clearExecutedCommands()

                instance:turnBluetoothOff()

                assert.is_false(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)

            it("should start auto-connect monitoring on startup if Bluetooth already enabled", function()
                setMockPopenOutput([[
object path "/org/bluez/hci0/dev_00_11_22_33_44_55"
   dict entry(
      string "org.bluez.Device1"
      array [
         dict entry(
            string "Address"
            variant string "00:11:22:33:44:55"
         )
         dict entry(
            string "Paired"
            variant boolean true
         )
      ]
   )
]])
                setMockExecuteResult(0)

                mock_plugin.settings.enable_auto_connect_polling = true

                local instance = KoboBluetooth.create()

                UIManager:_reset()
                instance:initWithPlugin(mock_plugin)

                assert.is_true(instance.dbus_monitor:hasCallback("kobobluetooth:auto_connect"))
            end)
        end)

        describe("direct connect loop", function()
            local instance
            local ring_a, ring_b
            local nodes
            local connects

            -- Counts the executed shell commands that match a pattern (StartDiscovery, StopDiscovery)
            local function countCommands(pattern)
                local count = 0

                for _, cmd in ipairs(getExecutedCommands()) do
                    if cmd:match(pattern) then
                        count = count + 1
                    end
                end

                return count
            end

            -- Runs the loop n times
            local function tick(n)
                for _ = 1, n do
                    if instance.direct_connect_task then
                        instance.direct_connect_task()
                    end
                end
            end

            local function hasReader(device)
                return instance.input_handler:getIsolatedReader(device.address) ~= nil
            end

            -- Builds an instance with Bluetooth on and auto-connect enabled whose device manager
            -- and input handler are stubbed: nodes[address] = true makes that device's input node
            -- exist (at /dev/input/<address>), connects lists the background attempts in order.
            local function setupLoop(devices, last_connected, stop_after_connect)
                setMockPopenOutput("variant boolean true")
                setMockExecuteResult(0)

                mock_plugin.settings.enable_auto_connect_polling = true
                mock_plugin.settings.disable_auto_connect_after_connect = stop_after_connect ~= false
                mock_plugin.settings.disable_auto_detection_after_connect = stop_after_connect ~= false
                mock_plugin.settings.bluetooth_last_connected = last_connected

                instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance:stopAutoConnectPolling(false)

                nodes = {}
                connects = {}

                instance.device_manager.devices_cache = {}
                instance.device_manager.loadDevices = function() end

                for _, device in ipairs(devices) do
                    instance.device_manager.devices_cache[device.address] = device
                end
                instance.device_manager.connectDeviceInBackground = function(_, device)
                    table.insert(connects, device.address)

                    return true
                end

                instance.input_handler.findInputNodeForDevice = function(handler, device)
                    local path = "/dev/input/" .. device.address

                    if nodes[device.address] and not handler:_isPathInUse(path) then
                        return path
                    end

                    return nil
                end

                UIManager:_reset()
                clearExecutedCommands()
                instance:startAutoConnectPolling(true)
            end

            before_each(function()
                ring_a = { address = "1D:01:FF:5A:0E:F6", name = "WX02", paired = true, connected = false, path = "/a" }
                ring_b = { address = "B7:55:EF:E0:3C:EA", name = "WX02", paired = true, connected = false, path = "/b" }
            end)

            it("should contact the device used last first and leave the other one to the scan", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)

                tick(1)
                assert.are.same({ ring_b.address }, connects)
                assert.are.equal(0, countCommands("StartDiscovery"))

                -- No scan while the attempt runs, no second blind attempt with two paired devices
                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS - 1)
                assert.are.equal(1, #connects)
                assert.are.equal(0, countCommands("StartDiscovery"))

                tick(1)
                assert.are.equal(1, #connects)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_true(instance.is_discovery_active)

                tick(40)
                assert.are.equal(1, #connects)
            end)

            it("should open the input node of the device that appears and stop auto-connect", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(1)

                nodes[ring_a.address] = true
                tick(1)

                assert.is_true(hasReader(ring_a))
                assert.is_false(hasReader(ring_b))
                assert.is_true(ring_a.connected)
                assert.is_nil(instance.direct_connect_task)
                assert.is_false(instance.is_auto_connect_active)
            end)

            it("should give two devices of the same model their own input nodes", function()
                setupLoop({ ring_a, ring_b }, nil, false)

                nodes[ring_a.address] = true
                tick(1)
                assert.are.equal(
                    "/dev/input/" .. ring_a.address,
                    instance.input_handler:getIsolatedReader(ring_a.address):getDevicePath()
                )
                assert.is_false(hasReader(ring_b))

                nodes[ring_b.address] = true
                tick(1)
                assert.are.equal(
                    "/dev/input/" .. ring_b.address,
                    instance.input_handler:getIsolatedReader(ring_b.address):getDevicePath()
                )
            end)

            it("should make at most DIRECT_CONNECT_MAX_ATTEMPTS attempts to a single device, then scan", function()
                setupLoop({ ring_a })

                tick(300)

                assert.are.equal(KoboBluetooth.DIRECT_CONNECT_MAX_ATTEMPTS, #connects)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_false(hasReader(ring_a))
            end)

            it("should pause a running scan for an attempt and resume it once the attempt had its time", function()
                setupLoop({ ring_a })
                instance.direct_connect_discovery_pending = false
                instance.is_discovery_active = true

                tick(1)
                assert.are.equal(1, countCommands("StopDiscovery"))
                assert.is_false(instance.is_discovery_active)

                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS)
                assert.are.equal(2, #connects)
                assert.are.equal(1, countCommands("StopDiscovery"))
                assert.are.equal(0, countCommands("StartDiscovery"))

                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_true(instance.is_discovery_active)
            end)

            it("should start the scan after DIRECT_CONNECT_DISCOVERY_DELAY_TICKS runs if nothing is missing", function()
                setupLoop({ ring_a }, nil, false)
                nodes[ring_a.address] = true

                tick(KoboBluetooth.DIRECT_CONNECT_DISCOVERY_DELAY_TICKS)
                assert.is_true(hasReader(ring_a))
                assert.are.equal(0, #connects)
                assert.are.equal(0, countCommands("StartDiscovery"))

                tick(1)
                assert.are.equal(1, countCommands("StartDiscovery"))
            end)

            it("should make no attempts when auto-connect starts for other reasons than Bluetooth coming on", function()
                setupLoop({ ring_a })
                instance:stopAutoConnectPolling(false)
                clearExecutedCommands()

                instance:startAutoConnectPolling()
                assert.are.equal(1, countCommands("StartDiscovery"))

                tick(40)
                assert.are.equal(0, #connects)

                nodes[ring_a.address] = true
                tick(1)
                assert.is_true(hasReader(ring_a))
            end)

            it("should let a manual connect wait for a pending background attempt", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(1)

                local sync_connects = 0
                instance.device_manager.connectDevice = function()
                    sync_connects = sync_connects + 1

                    return true
                end

                UIManager:_reset()
                assert.is_true(instance:connectToDevice(ring_a.address, true))
                assert.are.equal(0, sync_connects)
                assert.are.equal(0, instance.direct_connect_attempts_left)
                assert.are.equal(
                    "Bluetooth is busy, connecting in a moment...",
                    UIManager._show_calls[#UIManager._show_calls].text
                )

                -- The deferred request runs once the attempt had its time
                UIManager:executeScheduledTasks(1)
                assert.are.equal(1, sync_connects)
            end)

            it("should drop a deferred manual connect when the device connected meanwhile", function()
                setupLoop({ ring_a, ring_b }, ring_a.address)
                tick(1)

                local sync_connects = 0
                instance.device_manager.connectDevice = function()
                    sync_connects = sync_connects + 1

                    return true
                end

                UIManager:_reset()
                instance:connectToDevice(ring_a.address, false)

                nodes[ring_a.address] = true
                tick(1)
                assert.is_true(hasReader(ring_a))

                UIManager:executeScheduledTasks(1)
                assert.are.equal(0, sync_connects)
            end)

            it("should make no connect request on RSSI while a background attempt is pending", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(1)
                assert.are.same({ ring_b.address }, connects)

                -- Neither for the device the attempt is contacting nor for another one
                instance:onRssiPropertyChanged(ring_b.address, { RSSI = -50 })
                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.same({ ring_b.address }, connects)
            end)

            it("should not connect a device with an open input reader on RSSI", function()
                setupLoop({ ring_a }, nil, false)
                nodes[ring_a.address] = true
                tick(1)
                assert.is_true(hasReader(ring_a))

                -- The stack reports Connected late; the open reader is what counts
                ring_a.connected = false

                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.same({}, connects)
            end)

            it("should forget the RSSI of a device seen while a background attempt is pending", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(1)

                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.same({ ring_b.address }, connects)
                assert.is_nil(instance.last_seen_rssi[ring_a.address])

                -- The same reading after the attempt had its time is acted on
                instance.direct_connect_last_attempt_time = os.time() - 100
                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.same({ ring_b.address, ring_a.address }, connects)
            end)

            it("should connect a nearby device in the background and open it once its input node exists", function()
                setupLoop({ ring_a }, nil, false)
                instance:startAutoConnectPolling()

                local blocking_connects = 0
                instance.device_manager.connectDevice = function()
                    blocking_connects = blocking_connects + 1

                    return true
                end

                local waits = 0
                instance.input_handler.waitForBluetoothInputDevice = function()
                    waits = waits + 1

                    return nil
                end

                UIManager:_reset()
                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })

                -- Requested in a subprocess: nothing blocks, nothing is shown, the input is not open yet
                assert.are.same({ ring_a.address }, connects)
                assert.are.equal(0, blocking_connects)
                assert.are.equal(0, #UIManager._show_calls)
                assert.is_false(hasReader(ring_a))

                -- The loop opens the input node when the connection has produced it
                tick(3)
                assert.is_false(hasReader(ring_a))

                nodes[ring_a.address] = true
                tick(1)
                assert.is_true(hasReader(ring_a))
                assert.is_true(ring_a.connected)
                assert.are.equal("WX02 ready", UIManager._show_calls[#UIManager._show_calls].text)
                assert.are.equal(0, blocking_connects)
                assert.are.equal(0, waits)
            end)

            it("should record an RSSI-triggered attempt so the stack is left alone meanwhile", function()
                setupLoop({ ring_a })
                instance.direct_connect_attempts_left = KoboBluetooth.DIRECT_CONNECT_MAX_ATTEMPTS

                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.same({ ring_a.address }, connects)
                assert.is_true(instance:_pendingDirectConnectSeconds() > 0)

                -- No attempt of the loop, no second request on the next reading
                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS + 1)
                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -45 })
                assert.are.same({ ring_a.address }, connects)

                -- A manual connect waits for the attempt instead of failing with "in progress"
                local blocking_connects = 0
                instance.device_manager.connectDevice = function()
                    blocking_connects = blocking_connects + 1

                    return true
                end

                UIManager:_reset()
                assert.is_true(instance:connectToDevice(ring_a.address, true))
                assert.are.equal(0, blocking_connects)
                assert.are.equal(
                    "Bluetooth is busy, connecting in a moment...",
                    UIManager._show_calls[#UIManager._show_calls].text
                )
            end)

            it("should act on the next reading when the background connect does not start", function()
                setupLoop({ ring_a }, nil, false)
                instance:startAutoConnectPolling()

                local started = false
                instance.device_manager.connectDeviceInBackground = function(_, device)
                    table.insert(connects, device.address)

                    return started
                end

                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.equal(1, #connects)
                assert.is_nil(instance.last_seen_rssi[ring_a.address])
                assert.is_true(instance:_pendingDirectConnectSeconds() <= 0)

                started = true
                instance:onRssiPropertyChanged(ring_a.address, { RSSI = -50 })
                assert.are.equal(2, #connects)
                assert.are.equal(-50, instance.last_seen_rssi[ring_a.address])
                assert.is_true(instance:_pendingDirectConnectSeconds() > 0)
            end)

            it("should drop the remaining attempts when auto-connect restarts after a disconnect", function()
                setupLoop({ ring_a })
                tick(1)
                assert.are.equal(1, #connects)

                instance:startAutoConnectPolling()
                assert.are.equal(0, instance.direct_connect_attempts_left)

                tick(40)
                assert.are.equal(1, #connects)
            end)

            it("should make a single attempt when several devices are paired and one is already open", function()
                setupLoop({ ring_a, ring_b }, ring_b.address, false)
                nodes[ring_a.address] = true

                tick(1)
                assert.is_true(hasReader(ring_a))
                assert.are.same({ ring_b.address }, connects)
                assert.are.equal(0, instance.direct_connect_attempts_left)

                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS)
                assert.are.equal(1, #connects)
                assert.are.equal(1, countCommands("StartDiscovery"))
            end)

            it("should reserve nothing when the background connect does not start", function()
                setupLoop({ ring_a })
                instance.device_manager.connectDeviceInBackground = function(_, device)
                    table.insert(connects, device.address)

                    return false
                end
                instance.direct_connect_discovery_pending = false
                instance.is_discovery_active = true

                tick(1)
                assert.are.equal(1, #connects)
                assert.are.equal(1, countCommands("StopDiscovery"))
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_true(instance.is_discovery_active)
                assert.are.equal(KoboBluetooth.DIRECT_CONNECT_MAX_ATTEMPTS, instance.direct_connect_attempts_left)
                assert.is_nil(instance.direct_connect_rearm_tick)
                assert.is_true(instance:_pendingDirectConnectSeconds() <= 0)

                -- Tried again once the usual spacing has passed
                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS - 1)
                assert.are.equal(1, #connects)
                tick(1)
                assert.are.equal(2, #connects)
            end)

            it("should retry discovery when restoring it after a failed background connect fails", function()
                setupLoop({ ring_a })
                instance.device_manager.connectDeviceInBackground = function()
                    return false
                end
                instance.direct_connect_discovery_pending = false
                instance.is_discovery_active = true

                setMockExecuteResult(1)
                tick(1)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_false(instance.is_discovery_active)
                assert.is_true(instance.direct_connect_discovery_pending)

                setMockExecuteResult(0)
                tick(KoboBluetooth.DIRECT_CONNECT_DISCOVERY_DELAY_TICKS)
                assert.is_true(instance.is_discovery_active)
                assert.is_false(instance.direct_connect_discovery_pending)
            end)

            it("should retry a delayed discovery start that failed", function()
                setupLoop({ ring_a }, nil, false)
                nodes[ring_a.address] = true

                setMockExecuteResult(1)
                tick(KoboBluetooth.DIRECT_CONNECT_DISCOVERY_DELAY_TICKS + 1)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_false(instance.is_discovery_active)
                assert.is_true(instance.direct_connect_discovery_pending)

                setMockExecuteResult(0)
                tick(1)
                assert.are.equal(2, countCommands("StartDiscovery"))
                assert.is_true(instance.is_discovery_active)
                assert.is_false(instance.direct_connect_discovery_pending)
            end)

            it("should retry a discovery resume that failed", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(KoboBluetooth.DIRECT_CONNECT_ATTEMPT_TICKS)

                setMockExecuteResult(1)
                tick(1)
                assert.are.equal(1, countCommands("StartDiscovery"))
                assert.is_false(instance.is_discovery_active)
                assert.is_not_nil(instance.direct_connect_rearm_tick)

                setMockExecuteResult(0)
                tick(1)
                assert.are.equal(2, countCommands("StartDiscovery"))
                assert.is_true(instance.is_discovery_active)
                assert.is_nil(instance.direct_connect_rearm_tick)
            end)

            it("should drop a waiting manual connect when the plugin cleans up", function()
                setupLoop({ ring_a, ring_b }, ring_b.address)
                tick(1)

                local sync_connects = 0
                instance.device_manager.connectDevice = function()
                    sync_connects = sync_connects + 1

                    return true
                end

                UIManager:_reset()
                instance:connectToDevice(ring_a.address, false)
                assert.is_not_nil(instance.direct_connect_deferred)

                instance:_cleanup(false)
                assert.is_nil(instance.direct_connect_deferred)

                UIManager:executeScheduledTasks(1)
                assert.are.equal(0, sync_connects)
            end)

            it("should remember the device whose input node was opened last", function()
                setupLoop({ ring_a, ring_b }, ring_b.address, false)
                nodes[ring_a.address] = true

                local saved = 0
                mock_plugin.saveSettings = function()
                    saved = saved + 1
                end

                tick(1)
                assert.are.equal(ring_a.address, mock_plugin.settings.bluetooth_last_connected)
                assert.are.equal(1, saved)
            end)
        end)

        describe("enable on startup", function()
            local function createWithTurnOnStub(calls)
                local instance = KoboBluetooth.create()

                instance.turnBluetoothOn = function(_, is_resume)
                    table.insert(calls, is_resume)
                end

                return instance
            end

            it("should turn Bluetooth on once per run when enabled and Bluetooth is off", function()
                setMockPopenOutput("variant boolean false")
                mock_plugin.settings.enable_bluetooth_on_startup = true

                local calls = {}
                local instance = createWithTurnOnStub(calls)
                instance:initWithPlugin(mock_plugin)

                assert.are.same({ true }, calls)
                assert.is_false(instance.dbus_monitor:isActive())

                -- KOReader switches between file manager and reader: same object, initialised again
                instance:onClose()
                instance:initWithPlugin(mock_plugin)

                assert.are.equal(1, #calls)
            end)

            it("should do nothing when Bluetooth is already on", function()
                setMockPopenOutput("variant boolean true")
                mock_plugin.settings.enable_bluetooth_on_startup = true

                local calls = {}
                local instance = createWithTurnOnStub(calls)
                instance:initWithPlugin(mock_plugin)

                assert.are.same({}, calls)
                assert.is_true(instance.dbus_monitor:isActive())
            end)

            it("should do nothing when the setting is off", function()
                setMockPopenOutput("variant boolean false")

                local calls = {}
                local instance = createWithTurnOnStub(calls)
                instance:initWithPlugin(mock_plugin)

                assert.are.same({}, calls)
            end)

            it("should start the Bluetooth processes once the startup enable completes", function()
                setMockPopenOutput("variant boolean false")
                setMockExecuteResult(0)
                mock_plugin.settings.enable_bluetooth_on_startup = true

                local instance = KoboBluetooth.create()
                UIManager:_reset()
                instance:initWithPlugin(mock_plugin)

                assert.is_false(instance.dbus_monitor:isActive())

                setMockPopenOutput("variant boolean true")
                UIManager:executeScheduledTasks()

                assert.is_true(instance.dbus_monitor:isActive())
                assert.is_true(instance.bluetooth_standby_prevented)
            end)
        end)

        describe("plugin closed or initialised again during an enable", function()
            local ADDRESS = "00:11:22:33:44:55"

            -- An instance on which an asynchronous enable has been started and is not complete yet
            local function startEnable()
                setMockPopenOutput("variant boolean false")
                setMockExecuteResult(0)

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()
                instance:turnBluetoothOn()

                return instance
            end

            it("should start the Bluetooth processes after the plugin was initialised again", function()
                local instance = startEnable()

                instance:onClose()
                instance:initWithPlugin(mock_plugin)
                assert.is_false(instance.dbus_monitor:isActive())

                setMockPopenOutput("variant boolean true")
                UIManager:executeScheduledTasks()

                assert.is_true(instance.dbus_monitor:isActive())
                assert.is_true(instance.bluetooth_standby_prevented)
                assert.are.equal(1, UIManager._prevent_standby_calls)
            end)

            it("should not start the Bluetooth processes a second time", function()
                local instance = startEnable()
                local starts = 0
                local original_start = instance._startBluetoothProcesses
                instance._startBluetoothProcesses = function(self)
                    starts = starts + 1

                    return original_start(self)
                end

                -- The adapter is up before the poll notices: the next init starts the processes
                setMockPopenOutput("variant boolean true")
                instance:onClose()
                instance:initWithPlugin(mock_plugin)
                assert.are.equal(1, starts)
                assert.is_true(instance.dbus_monitor:isActive())

                local completed = false
                instance:_pollForBluetoothEnabledAndRestoreWifi(0, 1, 100, false, true, function()
                    completed = true
                end)

                assert.are.equal(1, starts)
                assert.is_true(completed)
                assert.are.equal(1, UIManager._prevent_standby_calls)
            end)

            it("should leave the processes to the next init while the plugin is closed", function()
                local instance = startEnable()

                instance:onClose()
                assert.is_true(instance.is_closed)

                setMockPopenOutput("variant boolean true")
                UIManager:executeScheduledTasks()
                assert.is_false(instance.dbus_monitor:isActive())

                local completed = false
                instance:_pollForBluetoothEnabledAndRestoreWifi(0, 1, 100, false, true, function()
                    completed = true
                end)
                assert.is_false(completed)
                assert.is_false(instance.dbus_monitor:isActive())

                -- The next init starts the processes, then runs the callback that was kept
                instance:initWithPlugin(mock_plugin)
                assert.is_false(instance.is_closed)
                assert.is_true(instance.dbus_monitor:isActive())
                assert.is_true(completed)
                assert.is_nil(instance.enable_completion_deferred)
            end)

            it("should discard the kept callback when Bluetooth is off again at the next init", function()
                local instance = startEnable()

                instance:onClose()
                setMockPopenOutput("variant boolean true")

                local completed = false
                instance:_pollForBluetoothEnabledAndRestoreWifi(0, 1, 100, false, true, function()
                    completed = true
                end)

                setMockPopenOutput("variant boolean false")
                instance:initWithPlugin(mock_plugin)

                assert.is_false(completed)
                assert.is_nil(instance.enable_completion_deferred)
            end)

            it("should make a connection requested before an enable that completed while closed", function()
                setMockPopenOutput("variant boolean false")
                setMockExecuteResult(0)
                mock_plugin.settings.paired_devices = { { name = "Test Device", address = ADDRESS } }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()
                assert.is_true(instance:connectToDevice(ADDRESS, false))
                instance:onClose()

                setMockPopenOutput("variant boolean true")
                UIManager:executeScheduledTasks()
                assert.is_not_nil(instance.enable_completion_deferred)

                -- initWithPlugin creates a new device manager: stub the class for the duration of the init
                local DeviceManager = require("src/lib/bluetooth/device_manager")
                local original_load = DeviceManager.loadDevices
                local original_connect = DeviceManager.connectDevice
                local connects = {}

                DeviceManager.loadDevices = function(self)
                    self.devices_cache = {
                        [ADDRESS] = { name = "Test Device", address = ADDRESS, paired = true, connected = false },
                    }
                end
                DeviceManager.connectDevice = function(_, device)
                    table.insert(connects, device.address)

                    return true
                end

                instance:initWithPlugin(mock_plugin)

                DeviceManager.loadDevices = original_load
                DeviceManager.connectDevice = original_connect

                assert.are.same({ ADDRESS }, connects)
                assert.is_nil(instance.enable_completion_deferred)
            end)

            it("should make a connection requested before the enable once the plugin is initialised again", function()
                setMockPopenOutput("variant boolean false")
                setMockExecuteResult(0)
                mock_plugin.settings.paired_devices = { { name = "Test Device", address = ADDRESS } }

                local instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)

                UIManager:_reset()
                assert.is_true(instance:connectToDevice(ADDRESS, false))

                instance:onClose()
                instance:initWithPlugin(mock_plugin)

                local connects = {}
                instance.device_manager.loadDevices = function() end
                instance.device_manager.devices_cache = {
                    [ADDRESS] = { name = "Test Device", address = ADDRESS, paired = true, connected = false },
                }
                instance.device_manager.connectDevice = function(_, device)
                    table.insert(connects, device.address)

                    return true
                end

                setMockPopenOutput("variant boolean true")
                UIManager:executeScheduledTasks()

                assert.are.same({ ADDRESS }, connects)
            end)
        end)

        describe("Footer Content Generation", function()
            local instance
            local mock_ui

            before_each(function()
                -- Setup device as MTK Kobo
                Device._isMTK = true
                Device.isKobo = function()
                    return true
                end
                setMockPopenOutput("variant boolean true")

                mock_plugin = {
                    settings = {
                        show_bluetooth_footer_status = nil, -- Will test with different values
                    },
                    saveSettings = function() end,
                }

                mock_ui = {
                    view = {
                        footer = {
                            settings = {
                                item_prefix = "icons",
                                all_at_once = true,
                                hide_empty_generators = false,
                            },
                        },
                    },
                }

                instance = KoboBluetooth.create()
                instance:initWithPlugin(mock_plugin)
                instance.ui = mock_ui
            end)

            describe("setupFooterContentGenerator", function()
                it("should create a footer content function", function()
                    assert.is_not_nil(instance.additional_footer_content_func)
                    assert.is_function(instance.additional_footer_content_func)
                end)
            end)

            describe("footer content with setting enabled (nil defaults to true)", function()
                before_each(function()
                    mock_plugin.settings.show_bluetooth_footer_status = nil
                    instance:setupFooterContentGenerator()
                end)

                it("should show Bluetooth on icon in icons mode when enabled", function()
                    setMockPopenOutput("variant boolean true")
                    local content = instance.additional_footer_content_func()
                    assert.is_string(content)
                    assert.is_not.equal("", content)
                    -- Should contain the Bluetooth on symbol (UTF-8 encoded)
                end)

                it("should show Bluetooth off icon in icons mode when disabled", function()
                    setMockPopenOutput("variant boolean false")
                    local content = instance.additional_footer_content_func()
                    assert.is_string(content)
                    assert.is_not.equal("", content)
                    -- Should contain the Bluetooth off symbol (UTF-8 encoded)
                end)

                it("should show text in text mode when enabled", function()
                    setMockPopenOutput("variant boolean true")
                    mock_ui.view.footer.settings.item_prefix = "text"
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("BT: On", content)
                end)

                it("should show text in text mode when disabled", function()
                    setMockPopenOutput("variant boolean false")
                    mock_ui.view.footer.settings.item_prefix = "text"
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("BT: Off", content)
                end)

                it("should show compact icon when enabled", function()
                    setMockPopenOutput("variant boolean true")
                    mock_ui.view.footer.settings.item_prefix = "compact_items"
                    local content = instance.additional_footer_content_func()
                    assert.is_string(content)
                    assert.is_not.equal("", content)
                    -- Should contain the Bluetooth on symbol
                end)

                it("should show compact icon when disabled", function()
                    setMockPopenOutput("variant boolean false")
                    mock_ui.view.footer.settings.item_prefix = "compact_items"
                    local content = instance.additional_footer_content_func()
                    assert.is_string(content)
                    assert.is_not.equal("", content)
                    -- Should contain the Bluetooth off symbol
                end)

                it("should hide when Bluetooth is off and hide_empty_generators is true", function()
                    setMockPopenOutput("variant boolean false")
                    mock_ui.view.footer.settings.hide_empty_generators = true
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)

                it("should not hide when Bluetooth is on and hide_empty_generators is true", function()
                    setMockPopenOutput("variant boolean true")
                    mock_ui.view.footer.settings.hide_empty_generators = true
                    local content = instance.additional_footer_content_func()
                    assert.is_string(content)
                    assert.is_not.equal("", content)
                end)
            end)

            describe("footer content with setting explicitly enabled (true)", function()
                before_each(function()
                    mock_plugin.settings.show_bluetooth_footer_status = true
                    instance:setupFooterContentGenerator()
                end)

                it("should show Bluetooth status when setting is true", function()
                    setMockPopenOutput("variant boolean true")
                    local content = instance.additional_footer_content_func()
                    assert.is_not.equal("", content)
                end)
            end)

            describe("footer content with setting disabled (false)", function()
                before_each(function()
                    mock_plugin.settings.show_bluetooth_footer_status = false
                    instance:setupFooterContentGenerator()
                end)

                it("should return empty string when setting is false", function()
                    setMockPopenOutput("variant boolean true")
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)

                it("should return empty string when disabled and Bluetooth is on", function()
                    setMockPopenOutput("variant boolean true")
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)

                it("should return empty string when disabled and Bluetooth is off", function()
                    setMockPopenOutput("variant boolean false")
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)
            end)

            describe("footer content when UI is nil", function()
                it("should return empty string when UI is nil", function()
                    instance.ui = nil
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)

                it("should return empty string when UI.view is nil", function()
                    instance.ui = {}
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)

                it("should return empty string when UI.view.footer is nil", function()
                    instance.ui = { view = {} }
                    local content = instance.additional_footer_content_func()
                    assert.are.equal("", content)
                end)
            end)
        end)
    end)
end)
