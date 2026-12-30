# Bluetooth support

The Kobo plugin provides Bluetooth management for compatible Kobo devices. You can enable/disable
Bluetooth, scan for nearby devices, pair and connect to devices, and manage paired devices from
KOReader.

## Supported devices

- Kobo Libra 2
- Kobo Clara 2E
- Kobo Libra Colour
- Kobo Clara BW / Colour
- Kobo Elipsa 2E

## How to use

- Open main menu and choose Settings → Network → Bluetooth.
- Use "Enable/Disable" to toggle Bluetooth.
- Open "Paired devices" to see devices you have previously paired (including devices paired via Kobo
  Nickel). From the paired devices list you can:
  - Connect or disconnect a device
  - Open the key binding configuration (when connected) to map device events to actions
  - Forget a device to unpair it and remove it from the list

**Note:** Paired devices can only be connected when they are nearby and discoverable. Use "Scan for
devices" to detect nearby devices (including paired devices that are currently discoverable). If a
paired device appears in the scan results, you can connect to it from the Paired devices list or
directly from the scan results.

## Configuring key bindings

When you connect a Bluetooth device that supports button input (such as a remote or keyboard), you
can map its buttons to KOReader actions.

To configure key bindings for a device:

1. Go to Paired devices and select the device you want to configure.
2. Choose "Configure key bindings" from the device menu - a list of available actions will appear.
3. Select an action you want to bind to a button.
4. Choose "Register button" - the system will now listen for the next button press on your device.
5. Press a button on your Bluetooth device - the system will capture and bind it to the selected
   action.
6. Repeat from step 3 for other actions you want to configure.

The available actions are defined in
[`src/lib/bluetooth/available_actions.lua`](https://github.com/OGKevin/kobo.koplugin/blob/main/src/lib/bluetooth/available_actions.lua).
If an action you need is missing, you can contribute by adding it to this file following the same
pattern as existing actions. See the plugin development documentation for details.

For more details, see [key-bindings](../settings/bluetooth-settings/key-bindings.md).

## Touch-screen style remotes

Some inexpensive page-turner rings and remotes, often sold for scrolling videos on a phone, do not
send button presses. They behave like a tiny touch screen and send a swipe or a tap for each button.
The plugin recognises these gestures, so such a remote is set up like any other one:

1. Pair and connect the remote from the Bluetooth menu.
2. Open its key bindings, choose an action such as "Next page", select "Register button" and press
   the button on the remote.

Each button registers as its own key, and a page turns as soon as the button is pressed. Two buttons
that make the same gesture, for example two "swipe up" buttons, cannot be told apart. Remotes that
behave like a mouse are not covered.

Tested with the **WX02** ring remote (sold as "wxlj-02", three buttons) on a Kobo Clara BW. The
technical details are in the developer documentation under
[Touch-screen style remotes](../dev/bluetooth/touch-screen-remotes.md).

### Swapping page-turn buttons when the screen is inverted

For a remote that is attached to the reader, for example built into a case, turning the reader
around to hold it in the other hand also flips the remote, so the upper button becomes the lower
one. Enable "Swap page-turn buttons when screen is inverted" in the Bluetooth settings to reverse
the next/previous page buttons while the screen is rotated 180°. Combined with a button bound to
"Invert rotation", the upper button then always turns the page the same way. The setting is off by
default and applies to all Bluetooth remotes.

## Dispatcher integration

The plugin registers Bluetooth actions with KOReader's dispatcher system at startup, allowing you to
control Bluetooth using gestures, profiles, or other dispatcher-aware features.

### Bluetooth Control Actions

The following control actions are registered automatically:

- **Enable Bluetooth** — Turns Bluetooth on
- **Disable Bluetooth** — Turns Bluetooth off
- **Toggle Bluetooth** — Toggles Bluetooth on/off based on current state
- **Scan for Bluetooth Devices** — Starts a device scan and shows results

### Device Connection Actions

The plugin also registers actions for each paired Bluetooth device, allowing you to connect to
specific devices directly via dispatcher actions.

All Bluetooth actions can be found in the dispatcher system under the "Device" category.

## Auto-detection of connecting devices

For Bluetooth devices that automatically reconnect (e.g., page turners that wake from sleep), you
can enable auto-detection polling. When enabled, the plugin monitors for newly connected devices and
automatically opens their input handlers so key bindings work immediately.

To enable auto-detection:

1. Open Settings → Network → Bluetooth → Settings → Auto-detection.
2. Enable "Auto-detect connecting devices" — this starts polling and will automatically open input
   handlers for devices that reconnect (for example, page turners that wake from sleep).
3. (Optional) Enable "Stop detection after connection" to stop polling once a device successfully
   connects; leave it disabled to continue detecting additional devices.

For devices that don't auto-connect, use the dispatcher "Connect to device" action instead. See the
[auto-detection settings documentation](../settings/bluetooth-settings/auto-detection.md) for
details on when to use each approach.

## Auto-connecting to nearby devices

For Bluetooth devices that require the Kobo to initiate the connection (devices in
discovery/pairing/broadcasting mode), you can enable auto-connect. When enabled, the plugin scans
for nearby paired devices and automatically connects to them when they come into range.

To enable auto-connect:

1. Open Settings → Network → Bluetooth → Settings → Auto-connect.
2. Enable "Auto-connect to nearby devices" — this starts scanning and will automatically connect to
   paired devices that come within range.
3. (Optional) Enable "Stop auto-connect after connection" to stop scanning once a device
   successfully connects; leave it disabled to continue scanning for additional devices.

Right after Bluetooth comes on, the plugin also contacts the device you used last directly, so a
remote that stayed switched on is usually back within a few seconds instead of waiting for the scan.
See
[Faster connection after Bluetooth comes on](../settings/bluetooth-settings/auto-connect.md#faster-connection-after-bluetooth-comes-on).

For devices that auto-reconnect on their own, use auto-detection instead. See the
[auto-connect settings documentation](../settings/bluetooth-settings/auto-connect.md) for details on
when to use each approach.

## Notes and tips

- Bluetooth is only supported on compatible Kobo devices (see list above). If your device does not
  support Bluetooth, the menu will not be shown.
- When Bluetooth is enabled, KOReader prevents the device from entering standby until you disable
  Bluetooth.
- The device will still automatically suspend or shutdown according to your power settings when
  Bluetooth is enabled.
- When you exit KOReader to Nickel, or power off or reboot from KOReader, the plugin turns Bluetooth
  off first, so that Nickel can use Bluetooth as usual. Restarting KOReader and USB mode leave
  Bluetooth on, as KOReader comes straight back.
- Paired devices are remembered in the plugin settings so you can reconnect even if Bluetooth is off
  at startup.
- "Enable on startup" (Settings → Network → Bluetooth → Settings) turns Bluetooth on when KOReader
  starts; see [Enable on Startup](../settings/bluetooth-settings/enable-on-startup.md).
