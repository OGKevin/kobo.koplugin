---
--- Power and firmware control for the NXP 88W8987 Wi-Fi/Bluetooth combo chip
--- of the Kobo Clara 2E.
---
--- The chip has one combined firmware image, and it is the Wi-Fi driver (mlan +
--- moal) that downloads it over SDIO. Without it nothing answers on the
--- Bluetooth UART, so a cold Bluetooth start needs the Wi-Fi *driver*, though
--- not a Wi-Fi connection. Nickel switches Wi-Fi on before Bluetooth for that reason.
---
--- The kernel counts the Wi-Fi and the Bluetooth function as separate users of
--- the chip's supply, which stays on while either is held. Loading sdio_bt_pwr
--- holds it for Bluetooth, so the Wi-Fi driver can be unloaded again afterwards
--- and the Bluetooth firmware keeps running.
---
--- See docs/dev/investigations/bluetooth/clara-2e/.

local ffi = require("ffi")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

require("ffi/posix_h")

pcall(ffi.cdef, "int open(const char *pathname, int flags, ...);")
pcall(ffi.cdef, "int close(int fd);")
pcall(ffi.cdef, "int ioctl(int fd, unsigned long request, ...);")

local C = ffi.C

local O_RDWR = 2

local NxpPower = {}

--- Netronix control device; the Wi-Fi function is powered through it.
NxpPower.NTX_IO_DEVICE = "/dev/ntx_io"

--- CM_WIFI_CTRL, the ioctl KOReader's enable-wifi.sh sends for this chip.
NxpPower.CM_WIFI_CTRL = 208

--- Where the kernel lists the loaded modules.
NxpPower.MODULES_FILE = "/proc/modules"

--- Kernel module that powers the Bluetooth function while loaded.
NxpPower.BT_POWER_MODULE = "sdio_bt_pwr"

--- The Wi-Fi driver and the module it depends on.
NxpPower.WIFI_MODULE = "moal"
NxpPower.WIFI_DEPENDENCY_MODULE = "mlan"

--- Module parameter selecting NXP's configuration for this chip, as Nickel passes it.
NxpPower.WIFI_MODULE_PARAMETERS = "mod_para=nxp/wifi_mod_para_sd8987.conf"

--- Nickel's settings; holds the Wi-Fi regulatory domain.
NxpPower.NICKEL_CONFIG_FILE = "/mnt/onboard/.kobo/Kobo/Kobo eReader.conf"

--- The network interface shows up here once the firmware is running.
NxpPower.NETWORK_CLASS_DIR = "/sys/class/net"

--- Pause after toggling power or (un)loading a module, as enable-wifi.sh does.
NxpPower.SETTLE_MICROSECONDS = 250000

--- Wait for the network interface: pause between checks, and how many checks (10 s).
NxpPower.INTERFACE_POLL_MICROSECONDS = 100000
NxpPower.INTERFACE_MAX_POLLS = 100

--- Left by the enable subprocess when it loaded the Wi-Fi driver, so the plugin
--- process knows it has one to release. /tmp is cleared at boot.
NxpPower.WIFI_LOADED_MARKER = "/tmp/kobo.koplugin-nxp-wifi-loaded"

---
--- Sends an integer ioctl to the Netronix control device.
--- @param request number
--- @param value number
--- @return boolean True if the kernel accepted it
function NxpPower.ntxIoctl(request, value)
    local fd = C.open(NxpPower.NTX_IO_DEVICE, O_RDWR)

    if fd < 0 then
        logger.warn("NxpPower: cannot open", NxpPower.NTX_IO_DEVICE)

        return false
    end

    local result = C.ioctl(fd, request, ffi.cast("int", value))
    local errno = ffi.errno()
    C.close(fd)

    if result < 0 then
        logger.warn("NxpPower: ioctl", request, value, "failed, errno:", errno)

        return false
    end

    return true
end

---
--- Whether a kernel module is loaded.
--- @param name string
--- @return boolean
function NxpPower.isModuleLoaded(name)
    local file = io.open(NxpPower.MODULES_FILE, "r")

    if not file then
        return false
    end

    local content = file:read("*a") or ""
    file:close()

    return ("\n" .. content):find("\n" .. name .. " ", 1, true) ~= nil
end

---
--- Directory of the radio's kernel modules.
--- @return string
function NxpPower.moduleDir()
    return "/drivers/" .. (os.getenv("PLATFORM") or "mx6sll-ntx") .. "/wifi"
end

---
--- Loads a kernel module unless it is loaded already.
--- @param name string
--- @param parameters string|nil Module parameters
--- @return boolean True if the module is loaded
function NxpPower.insertModule(name, parameters)
    if NxpPower.isModuleLoaded(name) then
        return true
    end

    local command = string.format("insmod %s/%s.ko", NxpPower.moduleDir(), name)

    if parameters then
        command = command .. " " .. parameters
    end

    logger.info("NxpPower:", command)

    local result = os.execute(command)

    -- KOReader's enable-wifi.sh may have loaded the module since the check above
    if result ~= 0 and not NxpPower.isModuleLoaded(name) then
        logger.warn("NxpPower: loading", name, "failed with exit code:", result)

        return false
    end

    ffiutil.usleep(NxpPower.SETTLE_MICROSECONDS)

    return true
end

---
--- Unloads a kernel module if it is loaded.
--- @param name string
--- @return boolean True if the module is not loaded anymore
function NxpPower.removeModule(name)
    if not NxpPower.isModuleLoaded(name) then
        return true
    end

    local result = os.execute("rmmod " .. name)

    if result ~= 0 then
        logger.warn("NxpPower: unloading", name, "failed with exit code:", result)

        return false
    end

    ffiutil.usleep(NxpPower.SETTLE_MICROSECONDS)

    return true
end

---
--- Parameters for the Wi-Fi driver. The regulatory domain matters if a Wi-Fi
--- connection is started before the plugin releases the driver, because
--- KOReader does not reload a driver that is already there.
--- @return string
function NxpPower.wifiModuleParameters()
    local file = io.open(NxpPower.NICKEL_CONFIG_FILE, "r")

    if not file then
        return NxpPower.WIFI_MODULE_PARAMETERS
    end

    local content = file:read("*a") or ""
    file:close()

    local country = ("\n" .. content .. "\n"):match("\nWifiRegulatoryDomain=(%u%u)%s")

    if not country then
        return NxpPower.WIFI_MODULE_PARAMETERS
    end

    return "reg_alpha2=" .. country .. " " .. NxpPower.WIFI_MODULE_PARAMETERS
end

---
--- Name of the Wi-Fi network interface.
--- @return string
function NxpPower.interface()
    return os.getenv("INTERFACE") or "mlan0"
end

---
--- Waits until the Wi-Fi driver has registered its network interface, which it
--- does only after the firmware was downloaded and has started.
--- @return boolean
function NxpPower.waitForInterface()
    local path = NxpPower.NETWORK_CLASS_DIR .. "/" .. NxpPower.interface()

    for _ = 1, NxpPower.INTERFACE_MAX_POLLS do
        if lfs.attributes(path, "mode") then
            return true
        end

        ffiutil.usleep(NxpPower.INTERFACE_POLL_MICROSECONDS)
    end

    logger.warn("NxpPower:", path, "did not appear, the firmware is not running")

    return false
end

---
--- Gets the combo firmware running by loading the Wi-Fi driver, unless it is
--- loaded already. Blocks for seconds: call it from a subprocess.
--- @return boolean True if the firmware is running
function NxpPower.loadFirmware()
    if NxpPower.isModuleLoaded(NxpPower.WIFI_MODULE) then
        logger.dbg("NxpPower: Wi-Fi driver already loaded")

        return NxpPower.waitForInterface()
    end

    logger.info("NxpPower: loading the Wi-Fi driver to start the Bluetooth firmware")

    -- Without the marker the driver would never be released again
    local marker, err = io.open(NxpPower.WIFI_LOADED_MARKER, "w")

    if not marker then
        logger.warn("NxpPower: cannot create", NxpPower.WIFI_LOADED_MARKER, "leaving Wi-Fi off:", err)

        return false
    end

    marker:close()

    if not NxpPower.ntxIoctl(NxpPower.CM_WIFI_CTRL, 1) then
        return false
    end

    ffiutil.usleep(NxpPower.SETTLE_MICROSECONDS)

    return NxpPower.insertModule(NxpPower.WIFI_DEPENDENCY_MODULE)
        and NxpPower.insertModule(NxpPower.WIFI_MODULE, NxpPower.wifiModuleParameters())
        and NxpPower.waitForInterface()
end

---
--- Whether the Wi-Fi driver was loaded by the plugin and not released yet.
--- @return boolean
function NxpPower.wasWifiLoadedForBluetooth()
    return lfs.attributes(NxpPower.WIFI_LOADED_MARKER, "mode") ~= nil
end

---
--- Forgets that the plugin loaded the Wi-Fi driver.
function NxpPower.clearWifiLoadedForBluetooth()
    os.remove(NxpPower.WIFI_LOADED_MARKER)
end

---
--- Unloads the Wi-Fi driver and powers the Wi-Fi function off, the way
--- KOReader's disable-wifi.sh does. The chip keeps its supply while
--- sdio_bt_pwr is loaded.
--- @return boolean True if Wi-Fi is off
function NxpPower.releaseWifi()
    logger.info("NxpPower: releasing the Wi-Fi driver")

    return NxpPower.removeModule(NxpPower.WIFI_MODULE)
        and NxpPower.removeModule(NxpPower.WIFI_DEPENDENCY_MODULE)
        and NxpPower.ntxIoctl(NxpPower.CM_WIFI_CTRL, 0)
end

---
--- Whether the Bluetooth function is powered.
--- @return boolean
function NxpPower.isBluetoothPowered()
    return NxpPower.isModuleLoaded(NxpPower.BT_POWER_MODULE)
end

---
--- Powers the Bluetooth function on.
--- @return boolean
function NxpPower.powerBluetoothOn()
    return NxpPower.insertModule(NxpPower.BT_POWER_MODULE)
end

---
--- Powers the Bluetooth function off.
--- @return boolean
function NxpPower.powerBluetoothOff()
    return NxpPower.removeModule(NxpPower.BT_POWER_MODULE)
end

return NxpPower
