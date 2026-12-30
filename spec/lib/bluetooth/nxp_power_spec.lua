---
--- Unit tests for the NXP combo chip helper.

local helper = require("spec.helper")

describe("NxpPower", function()
    local NxpPower
    local lfs
    local files
    local ioctls
    local original_ioctl
    local original_remove

    setup(function()
        NxpPower = require("src/lib/bluetooth/nxp_power")
        lfs = require("libs/libkoreader-lfs")
        files = helper.createWmtFileMocker()
        original_ioctl = NxpPower.ntxIoctl
        original_remove = os.remove
    end)

    before_each(function()
        resetAllMocks()
        lfs._clearFileStates()
        files.install()
        files.setContent(NxpPower.MODULES_FILE, "")
        files.setContent(NxpPower.NICKEL_CONFIG_FILE, "")
        files.setContent(NxpPower.WIFI_LOADED_MARKER, "")
        ioctls = {}

        NxpPower.ntxIoctl = function(request, value)
            table.insert(ioctls, { request, value })

            return true
        end
    end)

    after_each(function()
        NxpPower.ntxIoctl = original_ioctl
        os.remove = original_remove -- luacheck: ignore
        files.uninstall()
        lfs._clearFileStates()
    end)

    describe("isModuleLoaded", function()
        it("should match whole module names only", function()
            files.setContent(NxpPower.MODULES_FILE, "moal 667157 1 - Live\nmlan 514354 1 moal, Live\n")

            assert.is_true(NxpPower.isModuleLoaded("moal"))
            assert.is_true(NxpPower.isModuleLoaded("mlan"))
            assert.is_false(NxpPower.isModuleLoaded("lan"))
            assert.is_false(NxpPower.isModuleLoaded("sdio_bt_pwr"))
        end)

        it("should report false when the module list cannot be read", function()
            files.setFailure(NxpPower.MODULES_FILE)

            assert.is_false(NxpPower.isModuleLoaded("moal"))
        end)
    end)

    describe("loadFirmware", function()
        it("should power Wi-Fi and load the driver in order", function()
            assert.is_true(NxpPower.loadFirmware())

            assert.are.same({ { 208, 1 } }, ioctls)
            assert.are.same({
                "insmod /drivers/mx6sll-ntx/wifi/mlan.ko",
                "insmod /drivers/mx6sll-ntx/wifi/moal.ko mod_para=nxp/wifi_mod_para_sd8987.conf",
            }, getExecutedCommands())
        end)

        it("should pass the regulatory domain", function()
            files.setContent(NxpPower.NICKEL_CONFIG_FILE, "[General]\nWifiRegulatoryDomain=NL\nfoo=bar\n")

            assert.are.equal("reg_alpha2=NL mod_para=nxp/wifi_mod_para_sd8987.conf", NxpPower.wifiModuleParameters())
        end)

        it("should read a regulatory domain on an unterminated last line", function()
            files.setContent(NxpPower.NICKEL_CONFIG_FILE, "[General]\nWifiRegulatoryDomain=NL")

            assert.are.equal("reg_alpha2=NL mod_para=nxp/wifi_mod_para_sd8987.conf", NxpPower.wifiModuleParameters())
        end)

        it("should accept a module that something else loaded meanwhile", function()
            local original_execute = os.execute
            os.execute = function() -- luacheck: ignore
                files.setContent(NxpPower.MODULES_FILE, "mlan 1 1 - Live\n")

                return 1
            end

            local loaded = NxpPower.insertModule("mlan")
            os.execute = original_execute -- luacheck: ignore

            assert.is_true(loaded)
        end)

        it("should ignore a malformed regulatory domain", function()
            files.setContent(NxpPower.NICKEL_CONFIG_FILE, "WifiRegulatoryDomain=N;reboot\n")

            assert.are.equal(NxpPower.WIFI_MODULE_PARAMETERS, NxpPower.wifiModuleParameters())
        end)

        it("should not touch a driver that is already loaded", function()
            files.setContent(NxpPower.MODULES_FILE, "moal 1 1 - Live\n")
            files.setFailure(NxpPower.WIFI_LOADED_MARKER)

            assert.is_true(NxpPower.loadFirmware())
            assert.are.same({}, ioctls)
            assert.are.same({}, getExecutedCommands())
        end)

        it("should not load the driver when the marker cannot be created", function()
            files.setFailure(NxpPower.WIFI_LOADED_MARKER)

            assert.is_false(NxpPower.loadFirmware())
            assert.are.same({}, ioctls)
            assert.are.same({}, getExecutedCommands())
        end)

        it("should stop when the chip cannot be powered", function()
            NxpPower.ntxIoctl = function()
                return false
            end

            assert.is_false(NxpPower.loadFirmware())
            assert.are.same({}, getExecutedCommands())
        end)

        it("should stop when the dependency cannot be loaded", function()
            setMockExecuteResult(1)

            assert.is_false(NxpPower.loadFirmware())
            assert.are.equal(1, #getExecutedCommands())
        end)

        it("should fail when the network interface does not appear", function()
            lfs._setFileState("/sys/class/net/mlan0", { exists = false })

            assert.is_false(NxpPower.loadFirmware())
        end)
    end)

    describe("releaseWifi", function()
        it("should unload the driver before powering Wi-Fi off", function()
            files.setContent(NxpPower.MODULES_FILE, "moal 1 1 - Live\nmlan 1 1 - Live\n")

            assert.is_true(NxpPower.releaseWifi())
            assert.are.same({ "rmmod moal", "rmmod mlan" }, getExecutedCommands())
            assert.are.same({ { 208, 0 } }, ioctls)
        end)

        it("should keep Wi-Fi powered when the driver cannot be unloaded", function()
            files.setContent(NxpPower.MODULES_FILE, "moal 1 1 - Live\nmlan 1 1 - Live\n")
            setMockExecuteResult(1)

            assert.is_false(NxpPower.releaseWifi())
            assert.are.same({}, ioctls)
        end)
    end)

    describe("Bluetooth power", function()
        it("should load and unload the power module", function()
            assert.is_true(NxpPower.powerBluetoothOn())
            files.setContent(NxpPower.MODULES_FILE, "sdio_bt_pwr 591 0 - Live\n")
            assert.is_true(NxpPower.isBluetoothPowered())
            assert.is_true(NxpPower.powerBluetoothOff())

            assert.are.same({
                "insmod /drivers/mx6sll-ntx/wifi/sdio_bt_pwr.ko",
                "rmmod sdio_bt_pwr",
            }, getExecutedCommands())
        end)
    end)

    describe("marker", function()
        it("should tell whether the plugin loaded the driver", function()
            lfs._setFileState(NxpPower.WIFI_LOADED_MARKER, { exists = false })
            assert.is_false(NxpPower.wasWifiLoadedForBluetooth())

            lfs._clearFileStates()
            assert.is_true(NxpPower.wasWifiLoadedForBluetooth())
        end)

        it("should be removable", function()
            local removed
            os.remove = function(path) -- luacheck: ignore
                removed = path
            end

            NxpPower.clearWifiLoadedForBluetooth()
            assert.are.equal(NxpPower.WIFI_LOADED_MARKER, removed)
        end)
    end)
end)
