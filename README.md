# DisplayBridge

Use a Meta Quest 3S as a screen for your Mac or Windows PC, over USB-C or Wi-Fi.

## Features

- Extended or mirrored displays, with several windows on the Quest
- A different computer in each window (one over USB, others over Wi-Fi)
- Automatic discovery on Wi-Fi, with a one-time pairing code
- Computer sound on the Quest, the computer, or both
- Pointer clicks, drag and thumbstick scrolling
- Quality (Low, Balanced, High), 60/72/90 fps and adaptive bitrate
- Screen fit: stretch, crop or keep shape
- Live statistics

## Download

Get these from the [latest release](https://github.com/sayin131/DisplayBridge/releases/latest). Update all three together.

| File | For |
|---|---|
| `DisplayBridge.dmg` | Mac |
| `displaybridge-host.exe` | Windows |
| `quest.apk` | Quest |

See [REQUIREMENTS.md](REQUIREMENTS.md) before installing.

## Install

### Quest
    adb uninstall io.github.sayin131.displaybridge   # only when updating
    adb install quest.apk

Open it from **Unknown Sources**. Uninstalling erases saved computers, so pair again afterwards.

### Mac
1. Drag DisplayBridge from the `.dmg` to Applications.
2. Open it. If blocked: System Settings → Privacy & Security → **Open Anyway**.
3. Allow Screen Recording and Accessibility, then choose **Restart DisplayBridge** from the menu bar icon.

### Windows
1. Install FFmpeg and platform-tools, then restart the PC:

       winget install --id Gyan.FFmpeg -e
       winget install --id Google.PlatformTools -e

2. Run `displaybridge-host.exe`. It lives in the system tray.

## Connect

**USB:** plug in the cable, allow USB debugging in the headset, then **☰ → Connections → Wired (USB)**.

**Wi-Fi:** put both devices on one network. Turn on **Allow Wi-Fi connections** on the computer, pick it under **☰ → Connections**, and type the code it shows.

Point at the top centre of a window to see **☰**.

## Screens

- **Mac:** choose extended or mirror for each window from the menu bar.
- **Windows:** choose a screen for each window from the tray. An extra (extended) screen needs a Virtual Display Driver.

## Troubleshooting

| Problem | Try |
|---|---|
| USB will not connect | Run `adb devices`; the Quest should show `device`. Use a data cable. |
| Mac asks for permissions again | Check the two signing secrets below, then remove the old entry and allow again. |
| Black bars | Use an extended display, or set Screen fit to Stretch. |
| Lag on Wi-Fi | Choose Low or Balanced at 60 fps and keep adaptive bitrate on. |
| Computer not found | Guest, college and office networks often block discovery. |
| Windows problems | See `%APPDATA%\DisplayBridge.log` and `DisplayBridge-ffmpeg.log`. |

## Limits

- It is a flat screen. It does not run VR games.
- Wi-Fi video, sound, input and pairing are **not encrypted**. Use trusted networks only.
- The apps are not notarized or publisher-signed, so your computer may warn you.

## Building

Every push to `main` builds all three apps with GitHub Actions. A release is published only if every build passes.

For stable Mac permissions, run `./mac/scripts/make-ci-cert.sh` once and add the secrets `MAC_CERT_P12` and `MAC_CERT_PASSWORD`.

| Folder | Contents |
|---|---|
| `mac/` | Mac host (Swift), Quest app (Kotlin), scripts |
| `windows/` | Windows host (Rust) |

## Credits and license

MIT, see `LICENSE`. The Mac host and Android app are based on [MacExtend](https://github.com/parag/macextend) by Parag Arora. The Windows approach and protocol support draw on [DDisplay](https://github.com/VedantJJA/DDisplay) by VedantJJA.
