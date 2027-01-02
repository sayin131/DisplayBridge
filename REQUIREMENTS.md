# Requirements

## Quest
- Meta Quest 3S (tested). Android 12 (API 31) or newer is required by the app.
- Developer Mode on, to install the APK and to use USB

## Mac
- macOS 14 or newer
- Apple Silicon (the released build)
- Screen Recording and Accessibility permissions
- `adb`, for USB: `brew install --cask android-platform-tools`

## Windows
- Windows 10 or 11, 64-bit
- FFmpeg 6 or newer on PATH
- Android platform-tools (`adb`) on PATH, for USB
- Optional: Virtual Display Driver, for extended screens
- Recommended: a graphics card with NVENC, Quick Sync or AMF (otherwise the CPU encodes)

## Cable and network
- A USB-C cable that carries data, or
- Both devices on the same Wi-Fi network (5 GHz recommended)
- Firewall allows TCP 27183-27198 and UDP 27180 on private networks

## Building from source (GitHub Actions does this for you)

| App | Needs |
|---|---|
| Quest | JDK 17, Android SDK 35 |
| Mac | Xcode command line tools with Swift 5.9 or newer |
| Windows | Rust stable with the MSVC build tools; crate `embed-resource` 3 |
