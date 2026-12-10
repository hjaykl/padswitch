# PadSwitch

A macOS menu bar app that moves a Bluetooth trackpad between Macs along with
your keyboard. Built for keyboards with multiple Bluetooth profiles (like the
MoErgo Go60) and an Apple Magic Trackpad.

Run it on every Mac. Each one acts on its own; the Macs never talk to each other.

Keyboards like the Go60 stay connected to every profile at once, so the
keyboard announces switches itself. Make each Bluetooth profile key a macro:

```
⌃⌥⌘F20   (sent to the Mac you're leaving)
wait 100ms
BT_SEL n
wait 100ms
⌃⌥⌘F19   (sent to the Mac you're switching to)
```

- **⌃⌥⌘F19, switched to this Mac:** connect the trackpad, pairing it over Bluetooth if this Mac doesn't hold its pairing. It retries every 2s
  during the handover, then after 30s, 1m, 2m and every 5m, and gives up after
  30 minutes. Clicking Claim Now, or waking from sleep while the keyboard is on this Mac, starts over.
- **⌃⌥⌘F20, switched away:** delete this Mac's pairing with the trackpad,
  which frees it for the other Mac.

Apple trackpads keep a pairing with only one Mac at a time, so every switch
re-pairs. Deleting a pairing uses an undocumented macOS method, which a future
macOS could remove.

## Install

1. Download `PadSwitch.zip` from the latest release, unzip, and move
   `PadSwitch.app` to Applications.
2. It's ad-hoc signed, so macOS will block it the first time. Allow it in
   System Settings → Privacy & Security → Open Anyway, or run
   `xattr -dr com.apple.quarantine /Applications/PadSwitch.app`.
3. Open it and allow Bluetooth access.
4. Pair the trackpad with each Mac once (by cable), and pair the keyboard with
   each Mac on its own profile.
5. In Settings, turn on Launch at login.

Logs are in `~/Library/Logs/PadSwitch.log`.

## Build

Needs only the Xcode Command Line Tools:

```sh
./build.sh   # → build/PadSwitch.app and build/PadSwitch.zip (universal)
```
