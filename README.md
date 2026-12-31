# DisplayBridge

Use a Meta Quest 3S as an extra monitor for a Mac or Windows PC, over USB-C or Wi-Fi.

> **Status:** experimental. Basic use has been tried on a Quest 3S; many newer features are untested.

## Features

- Wired (USB-C) or Wi-Fi, with saved computers
- Extended display or mirroring of an existing screen
- Up to 16 Quest windows (practical limit depends on your computer)
- Picture shape and quality follow the Quest window size
- Controller pointer works as a mouse
- Hidden **☰** menu: point at the top centre of the window

## Download

Get the latest build from [Releases](https://github.com/sayin131/DisplayBridge/releases/latest):

| File | For |
|---|---|
| `quest.apk` | Meta Quest 3S |
| `DisplayBridge.dmg` | Mac (Apple Silicon, macOS 14+) |
| `displaybridge-host.exe` | Windows |

## Quest setup

1. Turn on **Developer Mode** in the Meta Horizon phone app.
2. Install `adb` (on Mac: `brew install --cask android-platform-tools`).
3. Connect a USB-C **data** cable and allow USB debugging in the headset.
4. Install: `adb install -r quest.apk`
5. Open **DisplayBridge** under **Unknown Sources**.

If the install reports a signature mismatch, run `adb uninstall io.github.sayin131.displaybridge` first. This also removes saved computers.

## Mac

1. Open the `.dmg` and drag **DisplayBridge** to **Applications**.
2. Open it. If blocked, use **System Settings → Privacy & Security → Open Anyway**.
3. Allow **Screen Recording** and **Accessibility**, then quit and reopen.
4. Use the menu bar item to choose what each window shows.

## Windows

1. Install FFmpeg 6+, Android platform-tools (both on PATH) and the [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver).
2. Set the display mode to **Extend**.
3. Run `displaybridge-host.exe` and answer its questions.

The app can't create virtual screens. Add more in the driver settings.

## Wi-Fi

Both devices must be on the same network.

- **Mac:** turn on **Allow Wi-Fi connections** in the menu, then reopen the menu to see the IP and pairing code.
- **Windows:** answer **y** to the Wi-Fi question to see them.
- **Quest:** **☰ → Connections → Add computer (Wi-Fi)**.

Wi-Fi traffic is **not encrypted**. Use it only on a network you trust.

## Multiple windows

Choose **☰ → New window**. Your computer asks which screen to show.

## Troubleshooting

| Problem | Try |
|---|---|
| `adb devices` shows nothing | Another cable or port |
| Black window | Check that the computer app is running and permitted |
| Black bars while mirroring | Resize the window to the screen's shape |
| Quest app crashes | `adb logcat -d -b crash` |
| Mac keeps asking for permissions | `tccutil reset ScreenCapture io.github.sayin131.displaybridge.host` and the same for `Accessibility`, then allow again |

## Building

Every push to `main` builds all three apps with GitHub Actions and publishes a release.

To keep Mac permissions across updates, run `./mac/scripts/make-ci-cert.sh` once and add the two secrets it asks for.

| Folder | Contents |
|---|---|
| `mac/` | Mac host (Swift), Quest app (Kotlin), scripts |
| `windows/` | Windows host (Rust) |

## Credits and license

MIT, see `LICENSE`. The Mac host and Android app are based on [MacExtend](https://github.com/parag/macextend) by Parag Arora. The Windows approach and protocol support draw on [DDisplay](https://github.com/VedantJJA/DDisplay) by VedantJJA.