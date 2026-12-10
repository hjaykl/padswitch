# PadSwitch

A macOS menu bar app that moves a Bluetooth trackpad between Macs along with
your keyboard. Built for keyboards with multiple Bluetooth profiles (like the
MoErgo Go60) and an Apple Magic Trackpad.

Run it on every Mac. Each one acts on its own; the Macs never talk to each other:

- **Keyboard switches to this Mac:** connect the trackpad. It retries every 2s
  during the handover, then after 30s, 1m, 2m and every 5m, and gives up after
  30 minutes. Waking from sleep or clicking Claim Now starts over.
- **Keyboard switches away:** disconnect the trackpad, and keep it
  disconnected briefly so it doesn't jump straight back.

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
