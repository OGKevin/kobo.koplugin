---
--- Unit tests for Clara2EBluetooth implementation.

require("spec.helper")

describe("Clara2EBluetooth", function()
    local Clara2EBluetooth
    local DbusAdapter
    local Device
    local KoboBluetooth
    local NetworkMgr
    local NxpPower
    local UIManager
    local enabled
    local marker
    local releases
    local turn_off_calls
    local turn_off_succeeds
    local turn_on_calls
    local turn_on_succeeds
    local subprocess_results
    local subprocess_finishes
    local original_model
    local original_is_mtk
    local originals

    local function patch(target, name, replacement)
        table.insert(originals, { target, name, target[name] })
        target[name] = replacement
    end

    local function lastMessage()
        return UIManager._show_calls[#UIManager._show_calls].widget.text
    end

    local function newInstance()
        local instance = Clara2EBluetooth:new()
        instance._startBluetoothProcesses = function() end
        instance._hasBluetoothProcesses = function()
            return true
        end

        return instance
    end

    before_each(function()
        resetAllMocks()
        package.loaded["src/lib/bluetooth/dbus_adapter"] = nil
        package.loaded["src/kobo_bluetooth"] = nil
        package.loaded["src/lib/bluetooth/implementations/libra2_bluetooth"] = nil
        package.loaded["src/lib/bluetooth/implementations/clara2e_bluetooth"] = nil

        Device = require("device")
        original_model = Device.model
        original_is_mtk = Device._isMTK
        Device.model = "Kobo_goldfinch"
        Device._isMTK = false

        UIManager = require("ui/uimanager")
        UIManager:_reset()
        NetworkMgr = require("ui/network/manager")
        NetworkMgr:_reset()
        NxpPower = require("src/lib/bluetooth/nxp_power")
        DbusAdapter = require("src/lib/bluetooth/dbus_adapter")
        KoboBluetooth = require("src/kobo_bluetooth")
        Clara2EBluetooth = require("src/lib/bluetooth/implementations/clara2e_bluetooth")

        originals = {}
        -- The mocked Device is not a Kobo by default
        patch(Device, "isKobo", function()
            return true
        end)
        enabled = false
        marker = false
        releases = 0
        turn_off_calls = 0
        turn_off_succeeds = true
        turn_on_calls = 0
        turn_on_succeeds = true

        patch(DbusAdapter, "isEnabled", function()
            return enabled
        end)
        patch(DbusAdapter, "turnOn", function()
            turn_on_calls = turn_on_calls + 1
            enabled = turn_on_succeeds
            marker = not NetworkMgr._wifi_on

            return turn_on_succeeds
        end)
        -- The subprocess runs inline here and records its result, unless a
        -- test sets subprocess_finishes to false to treat it as still running
        subprocess_results = {}
        subprocess_finishes = true
        patch(Clara2EBluetooth, "_writeEnableResult", function(token, ok)
            if subprocess_finishes then
                subprocess_results[token] = ok and "ok" or "failed"
            end
        end)
        patch(Clara2EBluetooth, "_readEnableResult", function(token)
            return subprocess_results[token]
        end)
        patch(DbusAdapter, "turnOff", function()
            turn_off_calls = turn_off_calls + 1

            if turn_off_succeeds then
                enabled = false
            end

            return turn_off_succeeds
        end)
        patch(NxpPower, "wasWifiLoadedForBluetooth", function()
            return marker
        end)
        patch(NxpPower, "clearWifiLoadedForBluetooth", function()
            marker = false
        end)
        patch(NxpPower, "releaseWifi", function()
            releases = releases + 1

            return true
        end)

        require("libs/libkoreader-lfs")._setFileState("/var/run/wpa_supplicant/wlan0", { exists = false })
    end)

    after_each(function()
        -- Backwards, so that a value patched twice gets its first original back
        for i = #originals, 1, -1 do
            local entry = originals[i]
            entry[1][entry[2]] = entry[3]
        end

        Device.model = original_model
        Device._isMTK = original_is_mtk
        NetworkMgr:_reset()
        UIManager:_reset()
        require("libs/libkoreader-lfs")._clearFileStates()
        package.loaded["src/lib/bluetooth/dbus_adapter"] = nil
    end)

    it("should be created for the Clara 2E only", function()
        assert.are.equal(Clara2EBluetooth.turnBluetoothOn, KoboBluetooth.create().turnBluetoothOn)
        assert.is_true(newInstance():isDeviceSupported())

        Device.model = "Kobo_io"
        assert.is_false(newInstance():isDeviceSupported())
        assert.are_not.equal(Clara2EBluetooth.turnBluetoothOn, KoboBluetooth.create().turnBluetoothOn)
    end)

    it("should refuse on other devices", function()
        Device.model = "Kobo_unsupported"
        newInstance():turnBluetoothOn()
        UIManager:executeScheduledTasks()

        assert.are.equal(0, turn_on_calls)
        assert.are.equal("Bluetooth not supported on this device", lastMessage())
    end)

    it("should enable Bluetooth and release the Wi-Fi driver it loaded", function()
        local instance = newInstance()
        local completed = 0

        instance:turnBluetoothOn(false, function()
            completed = completed + 1
        end)
        assert.is_true(KoboBluetooth.wifi_borrowed)
        UIManager:executeScheduledTasks()

        assert.are.equal(1, turn_on_calls)
        assert.are.equal(1, releases)
        assert.are.equal(1, completed)
        assert.is_false(KoboBluetooth.wifi_borrowed)
        assert.is_false(instance.enable_in_progress)
        assert.is_true(instance.bluetooth_standby_prevented)
        assert.are.equal("Bluetooth enabled", lastMessage())
        assert.are.equal("BluetoothStateChanged", UIManager._send_event_calls[1].event.name)
    end)

    it("should leave Wi-Fi alone when it was on already", function()
        NetworkMgr._wifi_on = true
        newInstance():turnBluetoothOn()
        assert.is_false(KoboBluetooth.wifi_borrowed)
        UIManager:executeScheduledTasks()

        assert.are.equal(1, turn_on_calls)
        assert.are.equal(0, releases)
    end)

    it("should leave Wi-Fi on when something started using it meanwhile", function()
        newInstance():turnBluetoothOn()
        NetworkMgr._connected = true
        UIManager:executeScheduledTasks()

        assert.are.equal(0, releases)
        assert.is_false(KoboBluetooth.wifi_borrowed)
    end)

    it("should ignore a marker left by an earlier run", function()
        marker = true
        NetworkMgr._wifi_on = true
        newInstance():turnBluetoothOn()
        UIManager:executeScheduledTasks()

        assert.are.equal(0, releases)
    end)

    it("should wait for a Wi-Fi connection KOReader is making", function()
        NetworkMgr.pending_connection = true
        newInstance():turnBluetoothOn()
        UIManager:executeScheduledTasks(3)
        assert.are.equal(0, turn_on_calls)

        NetworkMgr.pending_connection = false
        NetworkMgr._wifi_on = true
        UIManager:executeScheduledTasks()
        assert.are.equal(1, turn_on_calls)
        assert.are.equal(0, releases)
    end)

    it("should announce the Wi-Fi it borrows when the connection does not come up", function()
        NetworkMgr.pending_connection = true
        newInstance():turnBluetoothOn()
        assert.is_false(KoboBluetooth.wifi_borrowed)

        local borrowed_during_enable
        DbusAdapter.turnOn = function()
            borrowed_during_enable = KoboBluetooth.wifi_borrowed
            enabled = true

            return true
        end
        UIManager:executeScheduledTasks(KoboBluetooth.WIFI_RESTORE_MAX_POLLS + 5)

        assert.is_true(borrowed_during_enable)
        assert.is_false(KoboBluetooth.wifi_borrowed)
    end)

    it("should undo the enable when Bluetooth does not survive the Wi-Fi release", function()
        NxpPower.releaseWifi = function()
            enabled = false

            return true
        end
        local instance = newInstance()
        local completed = 0

        instance:turnBluetoothOn(false, function()
            completed = completed + 1
        end)
        UIManager:executeScheduledTasks()

        assert.are.equal(0, completed)
        assert.are.equal(1, turn_off_calls)
        assert.are.equal(1, UIManager._allow_standby_calls)
        assert.is_false(instance.bluetooth_standby_prevented)
        assert.are.equal("Failed to enable Bluetooth. Check device logs.", lastMessage())
    end)

    it("should keep standby prevented when the adapter cannot be stopped after the Wi-Fi release", function()
        NxpPower.releaseWifi = function()
            enabled = false

            return true
        end
        turn_off_succeeds = false
        local instance = newInstance()

        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks()

        assert.are.equal(1, turn_off_calls)
        assert.are.equal(0, UIManager._allow_standby_calls)
        assert.is_true(instance.bluetooth_standby_prevented)
        assert.are.equal("Failed to enable Bluetooth. Check device logs.", lastMessage())
    end)

    it("should keep the marker when releasing Wi-Fi fails and try again on the next enable", function()
        local release_succeeds = false
        NxpPower.releaseWifi = function()
            releases = releases + 1

            return release_succeeds
        end
        local instance = newInstance()

        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks()
        assert.are.equal(1, releases)
        assert.is_true(marker)
        assert.is_true(Clara2EBluetooth.wifi_release_failed)

        instance:turnBluetoothOff()
        release_succeeds = true
        -- The driver is still loaded
        NetworkMgr._wifi_on = true
        instance:turnBluetoothOn()

        assert.are.equal(2, releases)
        assert.is_false(marker)
        assert.is_false(Clara2EBluetooth.wifi_release_failed)
    end)

    it("should report a failure when the adapter comes up only after the wait", function()
        turn_on_succeeds = false
        NxpPower.releaseWifi = function()
            enabled = true

            return true
        end
        newInstance():turnBluetoothOn()
        UIManager:executeScheduledTasks(Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS + 5)

        assert.are.equal("Failed to enable Bluetooth. Check device logs.", lastMessage())
        assert.are.equal(0, #UIManager._send_event_calls)
    end)

    it("should not prevent standby twice after a turn-off that failed", function()
        local instance = newInstance()
        instance.bluetooth_standby_prevented = true
        instance:turnBluetoothOn()

        assert.are.equal(0, UIManager._prevent_standby_calls)
    end)

    it("should cancel an enable that is still being polled when turned off", function()
        subprocess_finishes = false
        turn_on_succeeds = false
        local instance = newInstance()
        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks(1)
        assert.is_true(instance.enable_in_progress)

        patch(DbusAdapter, "turnOff", function()
            enabled = false

            return true
        end)
        enabled = true
        instance:turnBluetoothOff()

        assert.is_false(instance.enable_in_progress)
        assert.are.equal(1, releases)
        assert.is_false(KoboBluetooth.wifi_borrowed)

        UIManager:executeScheduledTasks(Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS + 5)
        assert.are.equal("Bluetooth disabled", lastMessage())
        assert.are.equal(1, UIManager._allow_standby_calls)
    end)

    it("should cancel a queued enable when turned off", function()
        local instance = newInstance()
        instance:turnBluetoothOn()
        instance:turnBluetoothOff()

        assert.is_false(instance.enable_in_progress)
        assert.is_false(instance.bluetooth_standby_prevented)
        assert.is_false(KoboBluetooth.wifi_borrowed)
        assert.are.equal(1, UIManager._allow_standby_calls)
        assert.are.equal("Bluetooth disabled", lastMessage())

        UIManager:executeScheduledTasks()
        assert.are.equal(0, turn_on_calls)
    end)

    it("should cancel an enable that waits for Wi-Fi when turned off", function()
        NetworkMgr.pending_connection = true
        local instance = newInstance()
        local completed = 0

        instance:turnBluetoothOn(false, function()
            completed = completed + 1
        end)
        UIManager:executeScheduledTasks(3)
        instance:turnBluetoothOff()
        assert.is_false(instance.enable_in_progress)

        NetworkMgr.pending_connection = false
        NetworkMgr._wifi_on = true
        UIManager:executeScheduledTasks()

        assert.are.equal(0, turn_on_calls)
        assert.are.equal(0, completed)
        assert.are.equal(1, UIManager._allow_standby_calls)
    end)

    it("should turn Bluetooth off once it comes up after Disable was chosen", function()
        subprocess_finishes = false
        turn_on_succeeds = false
        local instance = newInstance()
        local completed = 0

        instance:turnBluetoothOn(false, function()
            completed = completed + 1
        end)
        UIManager:executeScheduledTasks(1)
        instance:turnBluetoothOff()
        assert.is_true(instance.enable_in_progress)
        assert.are.equal("Bluetooth disabled", lastMessage())

        enabled = true
        UIManager:executeScheduledTasks()

        assert.is_false(enabled)
        assert.are.equal(1, turn_off_calls)
        assert.are.equal(0, completed)
        assert.are.equal(1, releases)
        assert.is_false(instance.enable_in_progress)
        assert.is_false(KoboBluetooth.wifi_borrowed)
        assert.are.equal(1, UIManager._allow_standby_calls)
    end)

    it("should not report a failure for a disabled enable that times out", function()
        subprocess_finishes = false
        turn_on_succeeds = false
        local instance = newInstance()

        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks(1)
        instance:turnBluetoothOff()
        UIManager:executeScheduledTasks(Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS + 5)

        assert.is_false(instance.enable_in_progress)
        assert.are.equal("Bluetooth disabled", lastMessage())
        assert.are.equal(1, UIManager._allow_standby_calls)
    end)

    it("should not let the poll of a turned-off attempt complete a newer one", function()
        subprocess_finishes = false
        turn_on_succeeds = false
        local instance = newInstance()
        local first = 0
        local second = 0

        instance:turnBluetoothOn(false, function()
            first = first + 1
        end)
        UIManager:executeScheduledTasks(1)
        enabled = true
        instance:turnBluetoothOff()
        instance:turnBluetoothOn(false, function()
            second = second + 1
        end)
        UIManager:executeScheduledTasks(1)

        enabled = true
        subprocess_results[instance.enable_attempt.token] = "ok"
        UIManager:executeScheduledTasks()

        assert.are.equal(0, first)
        assert.are.equal(1, second)
        assert.are.equal("Bluetooth enabled", lastMessage())
    end)

    it("should run a callback asked for while enabling once the adapter is up", function()
        subprocess_finishes = false
        turn_on_succeeds = false
        local instance = newInstance()
        local completed = {}

        instance:turnBluetoothOn(false, function()
            table.insert(completed, "first")
        end)
        UIManager:executeScheduledTasks(1)
        instance:turnBluetoothOn(false, function()
            table.insert(completed, "second")
        end)

        enabled = true
        subprocess_results[instance.enable_attempt.token] = "ok"
        UIManager:executeScheduledTasks()

        assert.are.equal(1, turn_on_calls)
        assert.are.same({ "first", "second" }, completed)
    end)

    it("should ignore a second request while enabling", function()
        local instance = newInstance()
        instance:turnBluetoothOn()
        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks()

        assert.are.equal(1, turn_on_calls)
        assert.are.equal(1, UIManager._prevent_standby_calls)
    end)

    it("should report failure, release Wi-Fi and allow standby on timeout", function()
        turn_on_succeeds = false
        local instance = newInstance()
        instance:turnBluetoothOn()
        UIManager:executeScheduledTasks(Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS + 5)

        assert.are.equal(1, releases)
        assert.are.equal(1, UIManager._allow_standby_calls)
        assert.is_false(instance.bluetooth_standby_prevented)
        assert.is_false(instance.enable_in_progress)
        assert.are.equal("Failed to enable Bluetooth. Check device logs.", lastMessage())
        assert.are.equal(0, #UIManager._send_event_calls)
    end)

    describe("enable subprocess result", function()
        it("should report a failed enable without waiting for the timeout", function()
            turn_on_succeeds = false
            subprocess_finishes = true
            local instance = newInstance()
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks(3)

            assert.is_false(instance.enable_in_progress)
            assert.are.equal(1, releases)
            assert.are.equal(1, UIManager._allow_standby_calls)
            assert.is_false(instance.bluetooth_standby_prevented)
            assert.are.equal("Failed to enable Bluetooth. Check device logs.", lastMessage())

            -- Enable can be chosen again straight away
            turn_on_succeeds = true
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks()

            assert.are.equal(2, turn_on_calls)
            assert.are.equal("Bluetooth enabled", lastMessage())
        end)

        it("should keep waiting for the adapter after a successful subprocess", function()
            turn_on_succeeds = false
            subprocess_finishes = true
            local instance = newInstance()
            patch(Clara2EBluetooth, "_writeEnableResult", function(token)
                subprocess_results[token] = "ok"
            end)
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks(3)
            assert.is_true(instance.enable_in_progress)

            enabled = true
            UIManager:executeScheduledTasks()

            assert.are.equal("Bluetooth enabled", lastMessage())
        end)

        it("should wait for the subprocess when the adapter is up before it finishes", function()
            subprocess_finishes = false
            local instance = newInstance()
            local completed = 0
            instance:turnBluetoothOn(false, function()
                completed = completed + 1
            end)
            UIManager:executeScheduledTasks(1)
            assert.is_true(enabled)

            -- The takeover cycle: up, off and up again while the subprocess runs
            UIManager:executeScheduledTasks(3)
            enabled = false
            UIManager:executeScheduledTasks(3)
            enabled = true
            UIManager:executeScheduledTasks(3)

            assert.is_true(instance.enable_in_progress)
            assert.are.equal(0, completed)
            assert.are.equal(0, turn_off_calls)
            assert.are.equal(0, UIManager._allow_standby_calls)

            subprocess_results[instance.enable_attempt.token] = "ok"
            UIManager:executeScheduledTasks()

            assert.is_false(instance.enable_in_progress)
            assert.are.equal(1, completed)
            assert.are.equal("Bluetooth enabled", lastMessage())
        end)

        it("should accept an adapter that is up when the subprocess records no result", function()
            subprocess_finishes = false
            local instance = newInstance()
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks(10)
            assert.is_true(instance.enable_in_progress)

            -- Accepted once the wait runs out, as before the subprocess wrote results
            UIManager:executeScheduledTasks(Clara2EBluetooth.BLUETOOTH_ENABLE_MAX_POLLS + 5)

            assert.is_false(instance.enable_in_progress)
            assert.are.equal("Bluetooth enabled", lastMessage())
        end)

        it("should ignore a result recorded for another attempt", function()
            subprocess_finishes = false
            turn_on_succeeds = false
            local instance = newInstance()
            subprocess_results["stale-token"] = "failed"
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks(3)

            assert.is_true(instance.enable_in_progress)
        end)

        it("should end a cancelled attempt quietly when its subprocess fails", function()
            subprocess_finishes = false
            turn_on_succeeds = false
            local instance = newInstance()
            instance:turnBluetoothOn()
            UIManager:executeScheduledTasks(1)
            instance:turnBluetoothOff()
            assert.are.equal("Bluetooth disabled", lastMessage())

            subprocess_results[instance.enable_attempt.token] = "failed"
            UIManager:executeScheduledTasks(3)

            assert.is_false(instance.enable_in_progress)
            assert.are.equal("Bluetooth disabled", lastMessage())
            assert.are.equal(1, UIManager._allow_standby_calls)
        end)

        it("should give each attempt its own token", function()
            local instance = newInstance()
            instance:turnBluetoothOn()
            local first = instance.enable_attempt.token
            instance:turnBluetoothOff()
            instance:turnBluetoothOn()

            assert.are_not.equal(first, instance.enable_attempt.token)
        end)
    end)

    describe("enable result file", function()
        local path

        before_each(function()
            -- The patched ones are the stand-ins above: test the real ones here
            for i = #originals, 1, -1 do
                local entry = originals[i]

                if entry[1] == Clara2EBluetooth and entry[2]:match("EnableResult$") then
                    entry[1][entry[2]] = entry[3]
                end
            end

            path = os.tmpname()
            os.remove(path)
            patch(Clara2EBluetooth, "ENABLE_RESULT_FILE", path)
        end)

        after_each(function()
            os.remove(path)
            os.remove(path .. ".tmp")
        end)

        it("should read back what the subprocess wrote for the same attempt", function()
            assert.is_nil(Clara2EBluetooth._readEnableResult("1-1"))

            Clara2EBluetooth._writeEnableResult("1-1", false)
            assert.are.equal("failed", Clara2EBluetooth._readEnableResult("1-1"))
            assert.is_nil(Clara2EBluetooth._readEnableResult("1-2"))

            Clara2EBluetooth._writeEnableResult("1-2", true)
            assert.are.equal("ok", Clara2EBluetooth._readEnableResult("1-2"))
            assert.is_nil(io.open(path .. ".tmp", "r"))
        end)

        it("should remove the result when the attempt ends", function()
            Clara2EBluetooth._writeEnableResult("1-1", false)
            newInstance():_endEnableAttempt()

            assert.is_nil(io.open(path, "r"))
        end)
    end)

    describe("menu toggle", function()
        local menu
        local updates

        local function tapToggle(instance)
            local menu_items = {}
            instance:addToMainMenu(menu_items)
            menu_items.bluetooth.sub_item_table[1].callback(menu)
        end

        before_each(function()
            updates = 0
            menu = {
                show_parent = {},
                updateItems = function()
                    updates = updates + 1
                end,
            }
        end)

        it("should redraw the open menu once Bluetooth is up", function()
            UIManager:show(menu.show_parent)
            tapToggle(newInstance())
            assert.are.equal(0, updates)

            UIManager:executeScheduledTasks()
            assert.are.equal(1, updates)
        end)

        it("should not touch a menu that was closed meanwhile", function()
            UIManager:show(menu.show_parent)
            tapToggle(newInstance())
            UIManager:close(menu.show_parent)
            UIManager:executeScheduledTasks()

            assert.is_true(enabled)
            assert.are.equal(0, updates)
        end)
    end)

    it("should turn Bluetooth off through the adapter", function()
        local instance = newInstance()
        enabled = true
        instance.bluetooth_standby_prevented = true
        patch(DbusAdapter, "turnOff", function()
            return true
        end)

        instance:turnBluetoothOff()

        assert.is_false(instance.bluetooth_standby_prevented)
        assert.are.equal(1, UIManager._allow_standby_calls)
        assert.are.equal("Bluetooth disabled", lastMessage())
    end)
end)
