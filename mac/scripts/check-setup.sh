#!/bin/bash
# Milestone 0: verifies the one-time setup. Changes nothing, installs nothing.
set -uo pipefail
source "$(dirname "$0")/env.sh"
FAILED=0
ok()  { green "  OK   $*"; }
bad() { red   "  FIX  $*"; FAILED=1; }
warn(){ printf '\033[33m  WARN %s\033[0m\n' "$*"; }

echo "Mac"
v="$(sw_vers -productVersion)"; [ "${v%%.*}" -ge 14 ] && ok "macOS $v" || bad "macOS $v (need 14 Sonoma or newer)"
[ "$(uname -m)" = arm64 ] && ok "Apple Silicon" || warn "Intel Mac: works, but encoding uses more CPU"
xcode-select -p >/dev/null 2>&1 && ok "developer tools: $(xcode-select -p)" || bad "Apple developer tools missing: run xcode-select --install"
swift --version >/dev/null 2>&1 && ok "$(swift --version 2>&1 | head -1 | sed 's/.*\(Swift version [0-9.]*\).*/\1/')" || bad "swift not working: run xcode-select --install (or open Xcode once and accept the licence)"
ids="$(security find-identity -v -p codesigning)"
if security find-identity -p codesigning | grep -q '"DisplayBridge Local"'; then ok "signing identity: DisplayBridge Local"
elif echo "$ids" | grep -q '"Apple Development'; then ok "signing identity: $(echo "$ids" | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)"
else warn "no signing identity: permissions will reset on every rebuild (run ./scripts/make-signing-cert.sh)"; fi

echo "Android tools"
[ -n "$ADB" ] && ok "adb: $ADB" || bad "adb not found (./install.sh can download it)"
# The SDK and JDK are only needed to build the phone app yourself; install.sh can download a prebuilt one.
[ -d "$ANDROID_HOME/platforms" ] && ok "Android SDK: $ANDROID_HOME ($(ls "$ANDROID_HOME/platforms" | tr '\n' ' '))" || warn "no Android SDK: fine unless you build the phone app yourself"
if [ -x "${JAVA_HOME:-}/bin/java" ]; then ok "JDK: $("$JAVA_HOME/bin/java" -version 2>&1 | head -1)"; else warn "no JDK 17: fine unless you build the phone app yourself"; fi

echo "Phone"
if [ -n "$ADB" ]; then
    devices="$("$ADB" devices | awk 'NR>1 && NF>=2')"
    if echo "$devices" | grep -q unauthorized; then bad "phone not authorised: unlock it, accept 'Allow USB debugging?'"
    elif echo "$devices" | grep -qw device; then
        model="$("$ADB" shell getprop ro.product.model | tr -d '\r')"
        sdk="$("$ADB" shell getprop ro.build.version.sdk | tr -d '\r')"
        ok "phone: $model (Android SDK $sdk)"
        [ "$sdk" -ge 31 ] || bad "phone needs Android 12 (SDK 31) or newer"
        "$ADB" shell pm path io.github.sayin131.displaybridge >/dev/null 2>&1 && ok "DisplayBridge app installed" || warn "DisplayBridge app not installed yet (./scripts/install-android.sh)"
    else bad "no phone: plug in with a data cable, enable USB debugging"; fi
fi

echo "Built artifacts"
[ -d "$APP" ] && ok "DisplayBridge.app" || warn "DisplayBridge.app not built yet (./scripts/build-all.sh)"
[ -f "$APK" ] && ok "phone app: ${APK#$ROOT/}" || warn "phone app not built or downloaded yet (./install.sh)"

echo
[ $FAILED -eq 0 ] && green "All required checks passed." || red "Some checks need fixing (see FIX lines)."
exit $FAILED
