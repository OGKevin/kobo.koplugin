---
--- Unit tests for Clara2EAdapter module.

require("spec.helper")

describe("Clara2EAdapter", function()
    local Clara2EAdapter
    local Libra2Adapter
    local NxpPower
    local Subprocess
    local lfs
    local calls
    local state
    local originals

    setup(function()
        Clara2EAdapter = require("src/lib/bluetooth/adapters/clara2e_adapter")
        Libra2Adapter = require("src/lib/bluetooth/adapters/libra2_adapter")
        NxpPower = require("src/lib/bluetooth/nxp_power")
        Subprocess = require("src/lib/bluetooth/subprocess")
        lfs = require("libs/libkoreader-lfs")
        originals = {}

        for _, name in ipairs({ "isBluetoothPowered", "loadFirmware", "powerBluetoothOn", "powerBluetoothOff" }) do
            originals[name] = NxpPower[name]
        end
    end)

    before_each(function()
        resetAllMocks()
        lfs._clearFileStates()
        calls = {}
        state = { powered = false, firmware = true, power_on = true, power_off = true }

        NxpPower.isBluetoothPowered = function()
            return state.powered
        end
        NxpPower.loadFirmware = function()
            table.insert(calls, "loadFirmware")
            return state.firmware
        end
        NxpPower.powerBluetoothOn = function()
            table.insert(calls, "powerBluetoothOn")
            return state.power_on
        end
        NxpPower.powerBluetoothOff = function()
            table.insert(calls, "powerBluetoothOff")
            return state.power_off
        end
    end)

    after_each(function()
        lfs._clearFileStates()
    end)

    teardown(function()
        for name, original in pairs(originals) do
            NxpPower[name] = original
        end
    end)

    it("should inherit the BlueZ operations from the Libra 2 adapter", function()
        assert.are.equal(Libra2Adapter.connectDevice, Clara2EAdapter.connectDevice)
        assert.are.equal(Libra2Adapter.getManagedObjects, Clara2EAdapter.getManagedObjects)
        assert.are_not.equal(Libra2Adapter.turnOn, Clara2EAdapter.turnOn)
    end)

    describe("isEnabled", function()
        it("should not ask BlueZ while the Bluetooth function is unpowered", function()
            setMockPopenOutput("variant boolean true")

            assert.is_false(Clara2EAdapter.isEnabled())
        end)

        it("should be false while the UART is not attached", function()
            state.powered = true
            lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = false })
            setMockPopenOutput("variant boolean true")

            assert.is_false(Clara2EAdapter.isEnabled())
        end)

        it("should report what BlueZ says otherwise", function()
            state.powered = true
            setMockPopenOutput("variant boolean true")
            assert.is_true(Clara2EAdapter.isEnabled())

            setMockPopenOutput("variant boolean false")
            assert.is_false(Clara2EAdapter.isEnabled())
        end)
    end)

    describe("turnOn", function()
        it("should load the firmware before powering and attaching Bluetooth", function()
            assert.is_true(Clara2EAdapter.turnOn())

            assert.are.same({ "loadFirmware", "powerBluetoothOn" }, calls)
            assert.are.same({
                { "/sbin/hciattach", "-t", "20", "ttymxc1", "any", "1500000", "flow" },
            }, Subprocess._run_detached_calls)
            assert.are.same({ Libra2Adapter.BLUETOOTHD_ARGV }, Subprocess._start_daemon_calls)

            local commands = getExecutedCommands()
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_DAEMONS, commands[1])
            assert.are.equal(Libra2Adapter.COMMANDS_ON[2], commands[#commands])
        end)

        it("should restart an hciattach that outlived its power", function()
            local hciattach = Clara2EAdapter.HCIATTACH_ARGV[1]
            local original_execute = os.execute
            Subprocess._running_processes[hciattach] = true
            os.execute = function(command) -- luacheck: ignore
                if command == Clara2EAdapter.COMMAND_STOP_DAEMONS then
                    Subprocess._running_processes[hciattach] = nil
                end

                return original_execute(command)
            end

            local result = Clara2EAdapter.turnOn()
            os.execute = original_execute -- luacheck: ignore

            assert.is_true(result)
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_DAEMONS, getExecutedCommands()[1])
            assert.are.equal(1, #Subprocess._run_detached_calls)
        end)

        it("should fail when an old daemon does not exit", function()
            Subprocess._running_processes[Clara2EAdapter.HCIATTACH_ARGV[1]] = true

            assert.is_false(Clara2EAdapter.turnOn())
            assert.are.same({ "powerBluetoothOff" }, calls)
            assert.are.same({}, Subprocess._run_detached_calls)
        end)

        it("should reuse a running stack", function()
            state.powered = true
            Subprocess._running_processes[Clara2EAdapter.HCIATTACH_ARGV[1]] = true
            Subprocess._running_processes[Libra2Adapter.BLUETOOTHD_ARGV[1]] = true

            assert.is_true(Clara2EAdapter.turnOn())
            assert.are.same({}, calls)
            assert.are.same({}, Subprocess._run_detached_calls)
            assert.are.same({}, Subprocess._start_daemon_calls)
            assert.are.same(Libra2Adapter.COMMANDS_ON, getExecutedCommands())
        end)

        it("should undo the attempt when the firmware does not start", function()
            state.firmware = false

            assert.is_false(Clara2EAdapter.turnOn())
            assert.are.same({ "loadFirmware", "powerBluetoothOff" }, calls)
            assert.are.same({}, Subprocess._run_detached_calls)
        end)

        it("should undo the attempt when the UART cannot be attached", function()
            Subprocess._run_detached_result = false

            assert.is_false(Clara2EAdapter.turnOn())
            assert.are.equal("powerBluetoothOff", calls[#calls])
            assert.are.same({}, Subprocess._start_daemon_calls)
        end)

        it("should undo the attempt when bluetoothd cannot be started", function()
            Subprocess._start_daemon_result = false

            assert.is_false(Clara2EAdapter.turnOn())
            assert.are.equal("powerBluetoothOff", calls[#calls])
        end)
    end)

    describe("turnOff", function()
        it("should disconnect, stop the daemons and cut the power", function()
            assert.is_true(Clara2EAdapter.turnOff())
            assert.are.same(
                { Clara2EAdapter.COMMAND_POWER_OFF, Clara2EAdapter.COMMAND_STOP_DAEMONS },
                getExecutedCommands()
            )
            assert.are.same({ "powerBluetoothOff" }, calls)
        end)

        it("should cut the power even if BlueZ does not respond", function()
            setMockExecuteResult(1)

            assert.is_true(Clara2EAdapter.turnOff())
            assert.are.same({ "powerBluetoothOff" }, calls)
        end)

        it("should fail when the power cannot be cut", function()
            state.power_off = false

            assert.is_false(Clara2EAdapter.turnOff())
        end)
    end)
end)
