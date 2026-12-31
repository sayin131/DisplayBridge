#!/bin/bash
# Every day: plug in the phone, unfold it, run this. Ctrl+C stops everything.
# Extra options go to `displaybridge run`, e.g. ./scripts/run.sh --bitrate 30 --codec h264
set -euo pipefail
source "$(dirname "$0")/env.sh"
require_phone
[ -d "$APP" ] || { red "DisplayBridge.app not built: run ./scripts/build-all.sh"; exit 1; }

cleanup() {
    "$ADB" reverse --remove "tcp:$PORT" 2>/dev/null || true
    "$ADB" shell am force-stop io.github.sayin131.displaybridge 2>/dev/null || true
}
trap cleanup EXIT

# Install the phone app on first use, or update it after a rebuild.
if ! "$ADB" shell pm path io.github.sayin131.displaybridge 2>/dev/null | grep -q package: \
   || [ "$APK" -nt "$ROOT/client-android/build/.installed-$("$ADB" get-serialno)" ]; then
    yellow "installing phone app..."
    if ! out="$("$ADB" install -r "$APK" 2>&1)"; then
        # A copy signed with a different key (e.g. the release APK vs one you built) can't be updated in place.
        if echo "$out" | grep -q "INSTALL_FAILED_UPDATE_INCOMPATIBLE"; then
            "$ADB" uninstall io.github.sayin131.displaybridge >/dev/null && "$ADB" install "$APK" >/dev/null
        else red "phone app install failed: $out"; exit 1; fi
    fi
    mkdir -p "$ROOT/client-android/build"
    touch "$ROOT/client-android/build/.installed-$("$ADB" get-serialno)"
fi

"$ADB" reverse "tcp:$PORT" "tcp:$PORT" >/dev/null
"$ADB" shell am start -n io.github.sayin131.displaybridge/.MainActivity --ei port "$PORT" >/dev/null
green "phone app started; tunnel tcp:$PORT ready"
"$ROOT/scripts/displaybridge.sh" run --port "$PORT" "$@"
