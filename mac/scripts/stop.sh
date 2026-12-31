#!/bin/bash
# Stops the host (removing the virtual display), closes the phone app and removes the tunnel.
set -uo pipefail
source "$(dirname "$0")/env.sh"
pkill -INT -f "^$APP/Contents/MacOS/displaybridge" && echo "host stopped" || echo "host was not running"
if [ -n "$ADB" ]; then
    "$ADB" reverse --remove "tcp:$PORT" 2>/dev/null || true
    "$ADB" shell am force-stop io.github.sayin131.displaybridge 2>/dev/null || true
fi
