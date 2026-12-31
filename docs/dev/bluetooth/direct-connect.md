# Direct Connect After Enable

How the plugin connects paired devices quickly once Bluetooth is on, and how it keeps several
remotes apart. The code is in `src/kobo_bluetooth.lua` (`_startDirectConnect` and the helpers it
names) and `src/lib/bluetooth/input_device_handler.lua`.

## Why discovery alone is slow

Measured on a Clara BW with a WX02 ring remote (KOReader `crash.log`):

- Auto-connect acts once a discovery scan reports the device with an RSSI. Inquiry results arrive in
  batches roughly every 10 seconds, so a remote that is switched on is seen 18 to 28 seconds after
  Bluetooth comes up.
- The Kobo's Bluetooth service (`mtkbtd`) reports the `Connected` property up to 10 seconds after
  the HID link is up and the input node exists.
- `waitForBluetoothInputDevice` only looked for nodes that appeared after its initial snapshot, so a
  node that existed already ran into the 5 second timeout.

Together this made about 30 seconds from switching the remote on to the first page turn.

## The loop

`startAutoConnectPolling(true)` is called when Bluetooth has just come on (startup, manual enable,
auto-resume, or auto-connect switched on in the menu). It defers discovery and starts the direct
connect loop, a `UIManager:scheduleIn` task that runs every `DIRECT_CONNECT_TICK_SECONDS` (1 s):

1. `_openPresentInputNodes`: for every paired device without an open input reader, look for its
   input node (`InputDeviceHandler:findInputNodeForDevice`) and open it right away through
   `_onInputNodeDetected`, which mirrors what auto-detection does on the `Connected` signal. The
   cached `Connected` flag is ignored: right after a resume the stack may still report the device
   that was connected before standby as connected.
2. `_makeDirectConnectAttempt`: while the attempt budget lasts and the previous attempt has had its
   time (`DIRECT_CONNECT_ATTEMPT_TICKS`, 16 s), call `Device1.Connect` in the background
   (`DeviceManager:connectDeviceInBackground`) for one candidate, the device recorded in the
   `bluetooth_last_connected` setting first. Discovery is stopped for the attempt. If the background
   subprocess cannot be started, nothing is reserved: discovery goes on and the attempt is due again
   16 runs later.
3. Discovery starts, or resumes, once an attempt has had its time, or after
   `DIRECT_CONNECT_DISCOVERY_DELAY_TICKS` (4) runs when no attempt was made. A start that fails is
   tried again on the next run. From then on the RSSI-based path of auto-connect applies as before.

`startAutoConnectPolling()` without the flag, as called after a disconnect, runs the loop with no
attempts (a running loop drops the attempts it had left): only the node check, which also catches
connections the remote initiates.

The attempt budget is `DIRECT_CONNECT_MAX_ATTEMPTS` (2) when a single device is paired and one
attempt when several are, whether or not the others are connected (see below). A manual "Connect"
sets the budget to zero and, while an attempt is pending, waits for it
(`_connectAfterPendingAttempt`); the waiting request is dropped if Bluetooth is turned off or the
instance closes meanwhile. `onRssiPropertyChanged` skips a device with an open reader, and makes no
request while a background attempt is pending, whichever device that attempt is contacting: the
reading is forgotten, so the next one is acted on once the attempt is over.

## Nothing waits on the UI thread

KOReader runs plugins on its UI thread: while the plugin waits there, nothing on screen reacts.
Everything the plugin does on its own (opening connected devices when it starts, reacting to a
`Connected` signal, auto-connect) is therefore done without waiting. Only connections the user asks
for wait, see [What still blocks](#what-still-blocks).

Two observations on a Clara BW with WX02 ring remotes led to this, and the decisions listed under
each follow from them. The excerpts are from KOReader's `crash.log`.

### `Connected` does not mean an input node exists

The Bluetooth service at times reports a paired remote as connected although the plugin has not
asked for a connection and the remote has no input node. In the six cases logged the flag was gone
again within five seconds. It shows up in the device list that is read when the plugin starts:

```
19:45:16 InputDeviceHandler: Found connected device on startup: WX02
19:45:16 InputDeviceHandler: No input node yet for WX02
19:45:19 DbusMonitor: Property changes for 1D:01:FF:5A:0E:F6 : Connected=false
```

and as a `Connected=true` signal while the plugin runs. Here the service had just answered a connect
request with "already connected":

```
15:52:34 MtkAdapter: Connecting to device: /org/bluez/hci0/dev_1D_01_FF_5A_0E_F6
Error org.bluez.Error.AlreadyConnected: already connected
15:52:37 DbusMonitor: Property changes for 1D:01:FF:5A:0E:F6 : Connected=true
15:52:37 KoboBluetooth: Auto-opening input device for WX02
15:52:37 InputDeviceHandler: No input node yet for WX02
15:52:39 DbusMonitor: Property changes for 1D:01:FF:5A:0E:F6 : Connected=false
```

A wait for a node that never appears lasts its full length, so:

- **The wait for an input node is a scheduled task, not a sleep.** The node is looked for at once
  and then twice a second for five seconds. The wait ends early when the flag goes back to false or
  when the device has been opened some other way.
- **When the plugin starts, a device reported as connected is opened only on a node that matches
  it** by address or name. The fallback node is not used: the flag may be stale, or the device may
  be one that never has an input node, such as headphones.
- **After a `Connected=true` signal the node is chosen as for a manual connect**: a node that
  matches the device, else a Bluetooth input node that appeared after the signal, and after the last
  look the auto-detected node.
- **"Stop auto-connect after connection" still counts a reported connection**, with or without an
  input node. With a stale flag, auto-connect therefore starts when `Connected=false` arrives. A
  stale flag and a connected device without input cannot be told apart at that moment.
- **When KOReader initialises the plugin again** (it does when switching between file manager and
  reader), pending waits end and new ones start for the devices that are reported as connected then.

### A connect request takes seconds to return

`Device1.Connect` returns when the connection is up or has failed. Made synchronously, four connects
to a remote that was switched on took 1, 6, 8 and 11 seconds:

```
18:56:51 MtkAdapter: Connecting to device: /org/bluez/hci0/dev_B7_55_EF_E0_3C_EA
18:56:59 DeviceManager: Successfully connected to WX02
```

So:

- **Auto-connect makes the request in a background process** when the scan reports a paired remote
  nearby, as the loop does for its own attempts. Discovery keeps running meanwhile: a remote the
  scan has just reported answers at once.
- **The outcome of the request is not reported back.** The input is opened when its node exists, by
  the loop or on the `Connected=true` signal, whichever comes first, and "(name) ready" is shown.
  "Connected to …" and "Failed to connect to …" are not shown for auto-connect. A request that fails
  shows nothing, and the remote is tried again on a later reading.

  ```
  15:50:05 KoboBluetooth: Auto-connecting to nearby paired device: WX02
  15:50:05 MtkAdapter: Connecting to device in background: /org/bluez/hci0/dev_1D_01_FF_5A_0E_F6
  15:50:11 DbusMonitor: Property changes for 1D:01:FF:5A:0E:F6 : Connected=true
  15:50:11 KoboBluetooth: Auto-opening input device for WX02
  15:50:11 BluetoothInputReader: Opened /dev/input/event3 fd: 8
  ```

- **One request at a time.** The stack handles one connection at a time (see below), so for 16
  seconds after a request further readings make none (the reading is forgotten, so the next one is
  acted on), the loop makes no attempt of its own and a manual "Connect" waits.
- **The loop does not know about the request after KOReader initialises the plugin again.** It
  starts with a new attempt budget, as on every initialisation with Bluetooth on, and its attempt
  can meet the pending request. The stack refuses the second one and the input still opens:

  ```
  15:50:51 KoboBluetooth: Auto-connecting to nearby paired device: WX02
  15:50:51 MtkAdapter: Connecting to device in background: /org/bluez/hci0/dev_1D_01_FF_5A_0E_F6
  15:50:54 KoboBluetooth: Initialized on MTK device
  15:50:54 KoboBluetooth: Starting direct connect loop, attempts: 2
  15:50:55 MtkAdapter: Connecting to device in background: /org/bluez/hci0/dev_1D_01_FF_5A_0E_F6
  Error org.bluez.Error.InProgress: auto-pairing in progress
  15:50:58 KoboBluetooth: Input node present for WX02 - opening without waiting for D-Bus
  15:50:58 BluetoothInputReader: Opened /dev/input/event3 fd: 16
  ```

### What still blocks

Connections the user asks for (scan results and paired devices menus, dispatcher action) make the
D-Bus call on the UI thread, show their messages and then wait up to five seconds for the input
node.

## What the MTK stack does

Observed with two WX02 rings paired (same model, same name):

- The stack handles one connection at a time. A `Device1.Connect` to a device that is off occupies
  it for about 15 seconds ("connection timeout"); a request made meanwhile fails with
  `org.bluez.Error.InProgress: auto-pairing in progress`. A successful connect takes 8 to 12 seconds
  to complete, and the D-Bus call still ends in `NoReply` after 25 seconds. Hence the background
  subprocess and the 16 second spacing.
- A direct connect reaches the device that was connected last within about 5 seconds, whatever the
  order of switching the ring on and standby/wake. A direct connect to the _other_ ring times out
  even when it is on and no scan is running, while the scan sees it about 14 seconds after starting
  and the connect that follows succeeds at once. With several paired devices the loop therefore
  makes one attempt and hands over to the scan.
- An attempt made while discovery is running tends to time out even against the last-used device; an
  attempt made before the scan starts succeeds. Discovery is paused for the attempt.
- Connecting ring B while ring A is linked drops A. This is what the log shows (A's `Connected` goes
  false as B's HID link comes up); whether the stack's HID host, the kernel's HID layer or the rings
  themselves enforce it was not investigated.

Tried and reverted: contacting only the devices that were connected before standby (a ring
power-cycled before standby then had to wait for the scan, 25 s instead of 5 s), and a second blind
attempt to the other ring (it never succeeded).

## Input nodes of same-name devices

`/sys/class/input/eventN/device/uniq` holds the remote's Bluetooth address, with the byte order
reversed on MTK devices (`F6:0E:5A:FF:01:1D` for `1D:01:FF:5A:0E:F6`).
`InputDeviceHandler:findDeviceByName(name, address)` compares a node's `uniq` with the device's
address and never returns a node that an isolated reader already uses, so two remotes of the same
model are each opened on their own node. `waitForBluetoothInputDevice` applies the same match, which
also finds a node that existed before its snapshot.

A node without a `uniq` is matched by name alone. Two same-name remotes cannot be told apart on such
a node: the first one looked up gets it. The nodes of the MTK stack carry the address, so this only
concerns stacks that leave `uniq` empty.

The device open callback stores the address of the device opened last in `bluetooth_last_connected`
(plugin settings), and the ready notification names the device ("WX02 ready") rather than the node
path.

## Background subprocess and USB mass storage

The background `Device1.Connect` runs in a forked subprocess, because the call blocks for up to 25
seconds. Both adapters' `connectDeviceInBackground` call `Subprocess.detachFromStorage()`
(`src/lib/bluetooth/subprocess.lua`) in the child first. That releases the child's working directory
and the file descriptors it inherited on `/mnt/onboard`, which is what made USB mass storage fail
with "KoboUSBMS failed to setup an USBMS session" while an attempt was pending. The child is a fork
of KOReader and does not exec, so it keeps the memory mappings it inherited until it exits; the
detach does not release those.

## Enable on startup and plugin re-initialisation

The plugin keeps a single `KoboBluetooth` object for the whole KOReader run (`main.lua`). KOReader
closes the plugin and initialises it again whenever it switches between file manager and reader, so
`onClose`/`onCloseWidget` and `initWithPlugin` run on that same object many times.

- `enable_bluetooth_on_startup` turns Bluetooth on in `initWithPlugin` once per run; the object
  remembers that in `startup_enable_handled`.
- An asynchronous enable can still be in progress when the plugin is closed and initialised again.
  `_pollForBluetoothEnabledAndRestoreWifi` therefore checks two things when the adapter comes up. If
  the plugin is closed (`is_closed`), nothing is started and the enable's completion callback, which
  carries a connection requested while Bluetooth was off, is kept: the next `initWithPlugin` finds
  Bluetooth on, starts the processes as usual and then runs it (`_runDeferredEnableCompletion`). If
  that `initWithPlugin` has already started the processes (`_hasBluetoothProcesses`), they are not
  started a second time.

This covers startup, auto-resume and manual enables alike.

## Measurements

Clara BW, WX02 rings, times from Bluetooth coming on to a working remote:

| Situation                                         | Before     | After                                    |
| ------------------------------------------------- | ---------- | ---------------------------------------- |
| Same ring, after wake or after enabling Bluetooth | about 30 s | about 5 s                                |
| Switching to the other paired ring                | 20 to 30 s | about 35 s (15 s attempt, scan, connect) |
| Cold start with "Enable on startup"               | by hand    | about 8 s after KOReader starts          |
