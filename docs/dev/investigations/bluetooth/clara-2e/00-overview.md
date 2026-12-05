# Bluetooth Control on Kobo Clara 2E

## Device Information

- **Model**: Kobo Clara 2E (`Kobo_goldfinch`)
- **SoC**: Freescale i.MX6SLL
- **Radio**: NXP (Marvell) 88W8987 WiFi/Bluetooth combo chip
- **Bluetooth Stack**: Standard Linux BlueZ
- **D-Bus Service**: `org.bluez`

Once the stack is up, all [Libra 2 operations](../libra-2/02-operations.md) apply unchanged.

## Sources

These findings come from static analysis. The resulting sequence was then run on a device, see
[Device Test](#device-test).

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

## Device Test

Tested from 2026-11-30 to 2026-12-05 in daily use on one Clara 2E with firmware 4.38.23852, KOReader
v2026.07.2 and a Kobo Remote. The results of the first day are from KOReader's log. The tester
reported page turning and the results of the following week.

| Test                                           | Result                                                 |
| ---------------------------------------------- | ------------------------------------------------------ |
| Turn on with WiFi off                          | Bluetooth up after 4 to 5 seconds                      |
| WiFi driver unloaded once Bluetooth is up      | Remote connects afterwards                             |
| Turn off, then on again                        | Works                                                  |
| Connected remote                               | Opened as `/dev/input/event3`, button presses received |
| WiFi turned on with the remote connected       | Remote stays connected                                 |
| WiFi turned off with the remote connected      | No disconnect logged in the 26 seconds until USB mode  |
| Sleep (7 seconds) and wake with auto-resume    | Bluetooth up and remote opened 9 seconds after waking  |
| KOReader enables WiFi while Bluetooth comes up | Both succeed, WiFi is left to KOReader                 |
| USB mass storage mode with Bluetooth on        | Works                                                  |
| Returning to Nickel with Bluetooth on          | No issues                                              |
| Exiting and re-entering KOReader               | No issues                                              |
| Rebooting the Kobo                             | No issues                                              |
| Long sleeps over a week                        | No issues, no increased battery use noticed            |

Once during the week the remote did not connect until Bluetooth was turned off and on again. The
same happens with this remote on a stock Kobo without KOReader, so it does not appear to be caused
by the plugin.

Not tested: remotes other than the Kobo Remote.

## Known Issues

Suspending while Bluetooth is still being enabled is not handled: the enable is not cancelled.
