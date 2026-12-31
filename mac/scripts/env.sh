# Sourced by the other scripts. Finds the Android SDK, a JDK 17+ and adb without touching ~/.zshrc.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/host-mac/build/DisplayBridge.app"
APK_BUILT="$ROOT/client-android/app/build/outputs/apk/release/app-release.apk"
APK_DOWNLOADED="$ROOT/dist/DisplayBridge.apk"   # prebuilt, fetched by install.sh
APK="$APK_BUILT"; [ -f "$APK" ] || APK="$APK_DOWNLOADED"
REPO_URL="https://github.com/sayin131/DisplayBridge"
PORT="${DISPLAYBRIDGE_PORT:-27183}"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [ -z "${JAVA_HOME:-}" ] || [ ! -x "$JAVA_HOME/bin/java" ]; then
    for candidate in "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
                     "$HOME"/Library/Android/jdk/jdk-17*/Contents/Home; do
        if [ -x "$candidate/bin/java" ]; then export JAVA_HOME="$candidate"; break; fi
    done
fi
ADB="$ANDROID_HOME/platform-tools/adb"
[ -x "$ADB" ] || ADB="$(command -v adb || true)"

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[33m%s\033[0m\n' "$*"; }

# Exactly one authorised phone, or a clear error.
require_phone() {
    [ -n "$ADB" ] || { red "adb not found (expected $ANDROID_HOME/platform-tools/adb)"; exit 1; }
    local devices
    devices="$("$ADB" devices | awk 'NR>1 && NF>=2 {print $2}')"
    if echo "$devices" | grep -q unauthorized; then
        red "Phone is connected but not authorised: unlock it and accept 'Allow USB debugging?' (tick Always allow)."; exit 1
    fi
    case "$(echo "$devices" | grep -c '^device$')" in
        1) ;;
        0) red "No phone found. Plug it in with a USB-C data cable, enable USB debugging, then retry."; exit 1 ;;
        *) red "More than one Android device connected; unplug the others."; exit 1 ;;
    esac
}
