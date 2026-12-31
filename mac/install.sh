#!/bin/bash
# DisplayBridge installer. Safe to run again at any time (it also updates after a `git pull`).
# Never uses sudo. Asks before downloading anything or adding anything to your Mac.
set -euo pipefail
cd "$(dirname "$0")"
source scripts/env.sh

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
# Questions default to Yes; without a terminal to ask (e.g. piped), the answer is No.
ask()  { local a=n; if (: </dev/tty) 2>/dev/null; then read -r -p "$1 [Y/n] " a </dev/tty || a=n; fi
         [[ -z "$a" || "$a" =~ ^[Yy] ]]; }

bold "1/5  Checking this Mac"
v="$(sw_vers -productVersion)"
[ "${v%%.*}" -ge 14 ] || { red "macOS $v is too old: DisplayBridge needs macOS 14 Sonoma or newer."; exit 1; }
if ! xcode-select -p >/dev/null 2>&1 || ! swift --version >/dev/null 2>&1; then
    red "Apple's Command Line Tools (the Swift compiler) are missing."
    echo "A macOS installer window should open now. When it finishes, run ./install.sh again."
    xcode-select --install 2>/dev/null || true
    exit 1
fi
green "macOS $v, $(swift --version 2>&1 | grep -o 'Swift version [0-9.]*')"

bold "2/5  adb (Google's tool for talking to the phone over USB)"
if [ -z "$ADB" ]; then
    echo "adb isn't installed. It comes in Google's Android platform-tools (about 15 MB)."
    if ask "Download platform-tools from dl.google.com into ~/Library/Android/sdk?"; then
        tmp="$(mktemp -d)"
        curl -fL --progress-bar -o "$tmp/pt.zip" https://dl.google.com/android/repository/platform-tools-latest-darwin.zip
        mkdir -p "$ANDROID_HOME"; rm -rf "$ANDROID_HOME/platform-tools"
        unzip -q "$tmp/pt.zip" -d "$ANDROID_HOME"; rm -rf "$tmp"
        ADB="$ANDROID_HOME/platform-tools/adb"
    else
        red "DisplayBridge can't reach the phone without adb. Install platform-tools, then run ./install.sh again."; exit 1
    fi
fi
green "adb: $ADB"

bold "3/5  Signing certificate (keeps macOS permissions across rebuilds)"
if security find-identity -p codesigning | grep -q '"DisplayBridge Local"'; then
    green "using \"DisplayBridge Local\""
elif security find-identity -v -p codesigning | grep -q '"Apple Development'; then
    green "using your Apple Development certificate"
else
    echo "Without a certificate, macOS forgets the Screen Recording and Accessibility permissions every"
    echo "time the app is rebuilt. A local self-signed certificate fixes that (see scripts/make-signing-cert.sh)."
    if ask "Create a \"DisplayBridge Local\" signing certificate in your login keychain?"; then
        scripts/make-signing-cert.sh
    else
        yellow "skipped: the app will be signed ad hoc"
    fi
fi

bold "4/5  Building the Mac app"
make -C host-mac

bold "5/5  Phone app"
if [ -x "${JAVA_HOME:-}/bin/java" ] && [ -d "$ANDROID_HOME/platforms" ]; then
    echo "Android SDK and JDK found: building the phone app from source."
    scripts/build-all.sh
    APK="$APK_BUILT"
elif [ -f "$APK_BUILT" ]; then
    APK="$APK_BUILT"; green "using the phone app you built earlier"
else
    echo "Building the phone app needs the Android SDK and a JDK 17 (several GB)."
    echo "Instead, the installer can download the prebuilt app from this project's latest GitHub release."
    if ask "Download DisplayBridge.apk from $REPO_URL/releases?"; then
        mkdir -p dist
        curl -fL --progress-bar -o "$APK_DOWNLOADED.part" "$REPO_URL/releases/latest/download/DisplayBridge.apk"
        mv "$APK_DOWNLOADED.part" "$APK_DOWNLOADED"; APK="$APK_DOWNLOADED"
    else
        yellow "skipped: build it later with ./scripts/build-all.sh (see docs/BUILDING.md)"
    fi
fi
[ -f "$APK" ] && green "phone app: ${APK#$ROOT/}"

bold "Optional: one-click launcher"
if ask "Add \"Extend to Phone\" to your Applications folder (click to start, click again to stop)?"; then
    if [ -w /Applications ]; then scripts/install-launcher.sh /Applications
    else mkdir -p "$HOME/Applications"; scripts/install-launcher.sh "$HOME/Applications"; fi
fi

bold "Done. Next:"
cat <<'NEXT'
  1. On the phone: turn on Developer options and USB debugging (README → "Phone setup").
  2. Plug the phone in with a USB-C data cable and tap "Allow" on the USB debugging prompt.
  3. Start DisplayBridge: click "Extend to Phone", or run ./scripts/run.sh
     The phone app is installed automatically the first time.
  4. First run only: allow DisplayBridge under System Settings → Privacy & Security →
     Screen & System Audio Recording, and under Accessibility (for touch). Then start it again.
  Stuck? ./scripts/check-setup.sh says what's missing.
NEXT
