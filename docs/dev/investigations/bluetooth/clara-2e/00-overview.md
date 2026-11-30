# Bluetooth Control on Kobo Clara 2E

## Device Information

- **Model**: Kobo Clara 2E (`Kobo_goldfinch`)
- **SoC**: Freescale i.MX6SLL
- **Radio**: NXP (Marvell) 88W8987 WiFi/Bluetooth combo chip
- **Bluetooth Stack**: Standard Linux BlueZ
- **D-Bus Service**: `org.bluez`

Once the stack is up, all [Libra 2 operations](../libra-2/02-operations.md) apply unchanged.

## Sources

These findings come from static analysis, not from measurements on a device:

- Firmware 4.38.23852: `libnickel.so` (`NXPHciAttach`, `iMX6Netronix`, `WirelessWorkflowManager`)
  and the kernel configuration
- Kobo's published kernel source (`hw/imx6sll-clara2e`), `arch/arm/mach-imx/imx_ntx_io.c`
- KOReader's `enable-wifi.sh` and `disable-wifi.sh`
- [onatbas/bluetooth.koplugin](https://github.com/onatbas/bluetooth.koplugin), whose author lists
  the Clara 2E as tested

## Differences from Libra 2

|                 | Libra 2                              | Clara 2E                                          |
| --------------- | ------------------------------------ | ------------------------------------------------- |
| Radio           | Realtek RTL8723D                     | NXP 88W8987                                       |
| UART attach     | `rtk_hciattach -s 115200 ... rtk_h5` | `hciattach -n ttymxc1 any 1500000 flow -t 20`     |
| Firmware loaded | By `rtk_hciattach`, over the UART    | By the WiFi driver (`mlan` and `moal`), over SDIO |

`CONFIG_UHID`, `CONFIG_BT_HIDP` and `CONFIG_BT_HCIUART_H4` are built into the kernel, so no
additional module is needed for input devices.

## The WiFi Driver Is Needed First

`hciattach` with type `any` does not download firmware. The chip's combined WiFi/Bluetooth firmware
is downloaded when `moal` is loaded, so Nickel's `requestBluetoothOn` turns WiFi on first when it is
off. Only the driver is needed, not a connection.

## Power

The kernel keeps one bit for WiFi (`ntx_io` ioctl 208) and one for Bluetooth (the `sdio_bt_pwr`
module), and cuts the chip's supply only when both are clear. With `sdio_bt_pwr` loaded, the WiFi
driver can therefore be unloaded again. When both are off the firmware is lost.

## Turn On

1. If the WiFi driver is not loaded: `ntx_io 208 1`, then load `mlan.ko` and
   `moal.ko mod_para=nxp/wifi_mod_para_sd8987.conf`
2. Wait for the `mlan0` network interface, which appears once the firmware runs
3. Load `sdio_bt_pwr.ko`
4. Attach the UART with `hciattach`
5. Start `bluetoothd` and wait for `hci0` on D-Bus
6. Set `Powered` to true
7. If the plugin loaded the WiFi driver and nothing uses WiFi: unload `moal` and `mlan`, then
   `ntx_io 208 0`

KOReader's launcher unloads `sdio_bt_pwr` but leaves an `hciattach` started by Nickel running. The
plugin stops such a leftover before step 1.

## Turn Off

1. Set `Powered` to false
2. Stop `bluetoothd` and `hciattach` and wait for them to exit
3. Unload `sdio_bt_pwr`
