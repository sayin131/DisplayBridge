#!/bin/bash
# Installs (or updates) the phone app over USB.
set -euo pipefail
source "$(dirname "$0")/env.sh"
require_phone
[ -f "$APK" ] || { red "APK not built: run ./scripts/build-all.sh"; exit 1; }
"$ADB" install -r "$APK"
green "installed. Now: Settings → Apps → DisplayBridge → Battery → Unrestricted"
