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
        -- The mocked lfs reports every path as existing: no adapter is registered yet
        lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = false })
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
            lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = true })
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
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS, commands[1])
            assert.are.equal(Libra2Adapter.COMMANDS_ON[2], commands[#commands])
        end)

        it("should restart an hciattach that outlived its power", function()
            local hciattach = Clara2EAdapter.HCIATTACH_ARGV[1]
            local original_execute = os.execute
            Subprocess._running_processes[hciattach] = true
            os.execute = function(command) -- luacheck: ignore
                if command == Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS then
                    Subprocess._running_processes[hciattach] = nil
                end

                return original_execute(command)
            end

            local result = Clara2EAdapter.turnOn()
            os.execute = original_execute -- luacheck: ignore

            assert.is_true(result)
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS, getExecutedCommands()[1])
            assert.is_nil(getExecutedCommands()[2]:find("KILL", 1, true))
        end)

        it("should turn Bluetooth off and on once after taking over old daemons", function()
            local hciattach = Clara2EAdapter.HCIATTACH_ARGV[1]
            local original_execute = os.execute
            Subprocess._running_processes[hciattach] = true
            os.execute = function(command) -- luacheck: ignore
                if command == Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS then
                    Subprocess._running_processes[hciattach] = nil
                end

                return original_execute(command)
            end

            local result = Clara2EAdapter.turnOn()
            os.execute = original_execute -- luacheck: ignore

            assert.is_true(result)
            assert.are.same({
                "loadFirmware",
                "powerBluetoothOn",
                "powerBluetoothOff",
                "loadFirmware",
                "powerBluetoothOn",
            }, calls)
            assert.are.equal(2, #Subprocess._run_detached_calls)
            assert.are.equal(2, #Subprocess._start_daemon_calls)

            local commands = getExecutedCommands()
            local power_off
            for index, command in ipairs(commands) do
                if command == Clara2EAdapter.COMMAND_POWER_OFF then
                    power_off = index
                end
            end
            assert.is_not_nil(power_off)
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_DAEMONS, commands[power_off + 1])
            assert.are.equal(Libra2Adapter.COMMANDS_ON[2], commands[#commands])
        end)

        it("should not cycle Bluetooth when nothing was taken over", function()
            assert.is_true(Clara2EAdapter.turnOn())

            assert.are.equal(1, #Subprocess._run_detached_calls)
            for _, command in ipairs(getExecutedCommands()) do
                assert.are_not.equal(Clara2EAdapter.COMMAND_POWER_OFF, command)
            end
        end)

        it("should fail when the bring-up after the takeover fails", function()
            local hciattach = Clara2EAdapter.HCIATTACH_ARGV[1]
            local original_execute = os.execute
            local attaches = 0
            Subprocess._running_processes[hciattach] = true
            os.execute = function(command) -- luacheck: ignore
                if command == Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS then
                    Subprocess._running_processes[hciattach] = nil
                end

                return original_execute(command)
            end
            local original_run = Subprocess.runDetached
            Subprocess.runDetached = function(argv)
                attaches = attaches + 1
                table.insert(Subprocess._run_detached_calls, argv)

                return attaches == 1
            end

            local result = Clara2EAdapter.turnOn()
            os.execute = original_execute -- luacheck: ignore
            Subprocess.runDetached = original_run

            assert.is_false(result)
            assert.are.equal(2, attaches)
            assert.are.equal("powerBluetoothOff", calls[#calls])
        end)

        it("should kill an old daemon that ignores SIGTERM", function()
            local hciattach = Clara2EAdapter.HCIATTACH_ARGV[1]
            local original_execute = os.execute
            Subprocess._running_processes[hciattach] = true
            os.execute = function(command) -- luacheck: ignore
                if command == Clara2EAdapter.COMMAND_KILL_DAEMONS then
                    Subprocess._running_processes[hciattach] = nil
                end

                return original_execute(command)
            end

            local result = Clara2EAdapter.turnOn()
            os.execute = original_execute -- luacheck: ignore

            assert.is_true(result)
            local commands = getExecutedCommands()
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS, commands[1])
            assert.are.equal(Clara2EAdapter.COMMAND_KILL_DAEMONS, commands[2])
            assert.are.same({ "loadFirmware", "powerBluetoothOn" }, { calls[1], calls[2] })
        end)

        it("should fail when an old daemon does not exit", function()
            Subprocess._running_processes[Clara2EAdapter.HCIATTACH_ARGV[1]] = true

            assert.is_false(Clara2EAdapter.turnOn())
            local commands = getExecutedCommands()
            assert.are.equal(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS, commands[1])
            assert.are.equal(Clara2EAdapter.COMMAND_KILL_DAEMONS, commands[2])
            assert.are.same({ "powerBluetoothOff" }, calls)
            assert.are.same({}, Subprocess._run_detached_calls)
        end)

        it("should give old daemons only a short grace before killing them", function()
            assert.is_truthy(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS:find("killall -TERM hciattach", 1, true))
            assert.is_truthy(Clara2EAdapter.COMMAND_STOP_OLD_DAEMONS:find("-lt 20", 1, true))
            assert.is_truthy(Clara2EAdapter.COMMAND_KILL_DAEMONS:find("killall -KILL hciattach", 1, true))
        end)

        describe("with the hci0 of a killed hciattach", function()
            local ffiutil
            local original_usleep
            local sleeps

            before_each(function()
                ffiutil = require("ffi/util")
                original_usleep = ffiutil.usleep
                sleeps = 0
                lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = true })
            end)

            after_each(function()
                ffiutil.usleep = original_usleep
            end)

            it("should wait until it is unregistered before attaching", function()
                ffiutil.usleep = function()
                    sleeps = sleeps + 1

                    if sleeps == 5 then
                        lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = false })
                    end
                end

                assert.is_true(Clara2EAdapter.turnOn())
                assert.are.equal(5, sleeps)
                assert.are.same({ "loadFirmware", "powerBluetoothOn" }, calls)
                assert.are.equal(1, #Subprocess._run_detached_calls)
            end)

            it("should cycle the Bluetooth power when it stays registered", function()
                ffiutil.usleep = function() end
                NxpPower.powerBluetoothOn = function()
                    table.insert(calls, "powerBluetoothOn")
                    lfs._setFileState(Clara2EAdapter.HCI_DEVICE, { exists = false })

                    return state.power_on
                end

                assert.is_true(Clara2EAdapter.turnOn())
                assert.are.same({ "loadFirmware", "powerBluetoothOff", "powerBluetoothOn", "powerBluetoothOn" }, calls)
                assert.are.equal(1, #Subprocess._run_detached_calls)
            end)

            it("should fail when it never goes away", function()
                ffiutil.usleep = function()
                    sleeps = sleeps + 1
                end

                assert.is_false(Clara2EAdapter.turnOn())
                assert.are.equal(2 * Clara2EAdapter.STALE_ADAPTER_MAX_POLLS, sleeps)
                assert.are.same({}, Subprocess._run_detached_calls)
                assert.are.equal("powerBluetoothOff", calls[#calls])
            end)
        end)

        it("should log the registered adapters once Bluetooth is up", function()
            local logger = require("logger")
            local original_info = logger.info
            local logged = {}
            logger.info = function(...)
                table.insert(logged, table.concat({ ... }, " "))
            end
            lfs._setDirectoryContents(Clara2EAdapter.BLUETOOTH_CLASS_DIR, { ".", "..", "hci1", "hci0" })

            local result = Clara2EAdapter.turnOn()
            logger.info = original_info

            assert.is_true(result)
            assert.are.equal("Clara2EAdapter: Bluetooth adapters: hci0 hci1", logged[#logged])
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
