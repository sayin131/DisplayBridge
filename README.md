# DisplayBridge

Use a Meta Quest 3S as an extra monitor for a Mac or Windows PC over a USB-C cable.

> **Status:** experimental. Not yet tested on real hardware.

## Features

- Native Quest app, shown as a resizable window
- Hardware video encoding and decoding
- Controller pointer works as a mouse
- Runs over USB with `adb reverse`; no Wi-Fi needed while in use

## Get the builds

Open the **Actions** tab and download `DisplayBridge-apk` and, for Windows, `DisplayBridge-windows`.

## Set up the Quest

Turn on Developer Mode in the Meta Horizon phone app, connect a USB-C **data** cable and allow USB debugging in the headset.

## Mac

Needs macOS 14 or newer.

```bash
cd mac
mkdir -p dist && cp ~/Downloads/app-debug.apk dist/DisplayBridge.apk
./install.sh
./scripts/run.sh
```

Grant Screen Recording and Accessibility access when asked.

## Windows

1. Install FFmpeg 6+, Android platform-tools and the [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver).
2. Set the Windows display mode to **Extend**.
3. Run `adb install -r app-debug.apk`, then `displaybridge-host.exe`.
4. Open **DisplayBridge** under Unknown Sources on the Quest.

## Layout

| Folder | Contents |
|---|---|
| `mac/` | Mac host (Swift), Quest app (Kotlin) and scripts |
| `windows/` | Windows host (Rust) |

## Credits and license

MIT. The Mac host and Android app are based on [MacExtend](https://github.com/parag/macextend) by Parag Arora. The Windows approach and protocol support draw on [DDisplay](https://github.com/VedantJJA/DDisplay) by VedantJJA.
