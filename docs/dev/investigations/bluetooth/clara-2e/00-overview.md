# Bluetooth Control on Kobo Clara 2E

## Device Information

- **Model**: Kobo Clara 2E (`Kobo_goldfinch`)
- **SoC**: Freescale i.MX6SLL
- **Radio**: NXP (Marvell) 88W8987 WiFi/Bluetooth combo chip
- **Bluetooth Stack**: Standard Linux BlueZ
- **D-Bus Service**: `org.bluez`

Once the stack is up, all [Libra 2 operations](../libra-2/02-operations.md) apply unchanged.

## Sources

I worked out the sequence below by static analysis of these sources, then ran it on my own Clara 2E
(see [Device Test](#device-test)).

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

KOReader's launcher unloads `sdio_bt_pwr` and stops `bluetoothd`, but leaves an `hciattach` started
by Nickel running. The plugin stops such a leftover before step 1. If a remote was connected in
Nickel, that `hciattach` handles `SIGTERM` but then blocks in `tty_wait_until_sent`, waiting for the
UART to drain into a chip whose Bluetooth function has lost power. The wait is interruptible, so the
plugin waits 2 seconds after `SIGTERM`, then sends `SIGKILL` and waits up to 3 more. If a daemon is
still running after that, the plugin logs its pid, state and `wchan`.

The kernel unregisters the killed `hciattach`'s `hci0` only after it exits. Before attaching a new
UART, the plugin waits up to 3 seconds for `hci0` to go away. If it is still there, it unloads and
reloads `sdio_bt_pwr` and waits up to 3 seconds more. Once Bluetooth is up, it logs the adapters
under `/sys/class/bluetooth`.

After stopping daemons left by an earlier session, the plugin turns Bluetooth off (`Powered` false,
daemons stopped, `sdio_bt_pwr` unloaded), waits 2 seconds and brings it up again. Without this the
remote cannot connect (see [Starting from Nickel](#starting-from-nickel-with-the-remote-connected)).

Because the adapter is briefly up before this cycle, KOReader waits for the enable subprocess to
record its result before it treats an adapter that is up as the end of the enable. Without that wait
it once took the first "up" as success, saw the adapter go down during the cycle, turned it off and
reported a failure, while the subprocess brought it up again 4 seconds later. If the subprocess
records no result, an adapter that is up is accepted when the 150-second wait runs out.

## Turn Off

1. Set `Powered` to false
2. Stop `bluetoothd` and `hciattach` and wait for them to exit
3. Unload `sdio_bt_pwr`

The plugin also does this when KOReader exits to Nickel or powers off (any exit code other than 85
for a restart or 86 for USB mode), through a hook on `Device:exit`. KOReader's launcher does nothing
about Bluetooth on exit, so without the hook the plugin's daemons kept running into Nickel (see
[Starting from Nickel](#starting-from-nickel-with-the-remote-connected)).

## Device Test

I tested this on my Clara 2E (firmware 4.38.23852, KOReader v2026.07.2) with a Kobo Remote, using it
daily from 2026-11-30 to 2026-12-05. On the first day I checked KOReader's log after each step. For
the rest of the week I used the device normally, turning pages with the remote, and noted anything
that went wrong.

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
| Rebooting the Kobo                             | No issues (Bluetooth off in Nickel, see below)         |
| Long sleeps over a week                        | No issues, no increased battery use noticed            |

Once during that week the remote did not connect until I turned Bluetooth off and on again. My
partner sometimes sees the same thing with this remote on a stock Kobo without KOReader, so I don't
think the plugin causes it.

I have kept using the remote since then, and up to today (2026-12-13) it has worked without
problems.

I have only tested the Kobo Remote, not other remotes.

### Starting from Nickel with the remote connected

On 2026-12-16 I took the battery out. Nickel booted with Bluetooth on and connected the remote.
After that, "Enable on startup" failed every time I started KOReader from Nickel (four times,
including after a reboot). Each time the log said `The previous Bluetooth daemons did not exit`, 4
seconds after the plugin started enabling. At that point the plugin waited only 3 seconds for the
old daemons. It also reported the failure only after its 80-second wait ran out, and ignored Enable
until then.

On 2026-12-17 I tested a first fix, which waited 12 seconds after `SIGTERM` and then sent `SIGKILL`.
`hciattach` was still in `tty_wait_until_sent` after 12 seconds, and `SIGKILL` ended it at once.
Bluetooth came up, but the remote did not connect: each attempt failed at once with
`le-connection-abort-by-local`, an error that does not appear anywhere else in my logs. Once I
turned Bluetooth off and on in KOReader, the remote connected within a second. I suspect that the
new adapter was attached before the old `hci0` was gone, but the log did not show which adapters
existed.

The next version killed the old daemons after 2 seconds and waited for the old `hci0` to go away.
That `hci0` was already gone, only `hci0` was registered afterwards, and the remote was refused in
the same way until I turned Bluetooth off and on. So a leftover adapter is not the cause. In that
test the leftover `bluetoothd` also ignored `SIGTERM` (`wchan poll_schedule_timeout`). The leftover
daemons were the plugin's own from an earlier KOReader session: Nickel had kept them running rather
than starting its own.

I still don't know why the remote is refused after a takeover. The plugin now turns Bluetooth off
and on once after a takeover, which is what worked by hand every time (see [Turn On](#turn-on)). A
failed enable is reported as soon as its subprocess gives up, so that Enable can be chosen again
right away. With this version the remote connected after a start from Nickel.

That test also showed where the leftover daemons came from. When I exited KOReader to Nickel with
Bluetooth on, Nickel showed Bluetooth as off and could not turn it on. The plugin had left its
`hciattach` and `bluetoothd` running (in the 08:02 test, the pids from 07:54 survived a USB mode
session and an exit to Nickel), and Nickel could not start its own. When KOReader started next, the
launcher cut the chip's power under that `hciattach`, which is the state the takeover deals with.
The plugin now turns Bluetooth off when KOReader exits (see [Turn Off](#turn-off)). The takeover is
still needed when Nickel itself had Bluetooth on, as after my battery-out reboot. I have not yet
tested the exit hook on the device.

On the evening of 2026-12-17 I tested the exit hook. Exiting to Nickel and power-off turned
Bluetooth off, while restart and USB mode left it on. Bluetooth came up and the remote connected
after each of three starts from Nickel, all of them takeovers of Nickel's own daemons.

Then I turned Bluetooth off in Nickel and started KOReader. There was nothing to take over:
Bluetooth was up 2 seconds after the plugin started enabling, and the remote connected a second
later. Before that start, exiting to Nickel had turned Bluetooth off again. I have not yet tested
the wait for the enable subprocess (see [Turn On](#turn-on)) after a takeover.

## Known Issues

Suspending while Bluetooth is still being enabled is not handled: the enable is not cancelled.
