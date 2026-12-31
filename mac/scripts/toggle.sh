#!/bin/bash
# One-click start/stop, used by "Extend to Phone.app" (see scripts/install-launcher.sh).
# Running and the phone tunnel is up → stop. Otherwise → (re)start and report how it went.
# Prints one short line for the notification.
set -uo pipefail
source "$(dirname "$0")/env.sh"
BIN="$APP/Contents/MacOS/displaybridge"
LOG="$HOME/Library/Logs/DisplayBridge/host.log"
RUNLOG="$HOME/Library/Logs/DisplayBridge/run.log"

if pgrep -f "^$BIN" >/dev/null && "$ADB" reverse --list 2>/dev/null | grep -q "tcp:$PORT"; then
    "$ROOT/scripts/stop.sh" >/dev/null 2>&1
    echo "Stopped. The phone display is gone."
    exit 0
fi

# Leftover host from an unplug, or nothing running: start fresh.
pgrep -f "^$BIN" >/dev/null && { "$ROOT/scripts/stop.sh" >/dev/null 2>&1; sleep 1; }
msg="$( (require_phone) 2>&1 )" || { echo "$msg" | sed 's/\x1b\[[0-9;]*m//g'; exit 1; }

mkdir -p "$(dirname "$RUNLOG")"
nohup "$ROOT/scripts/run.sh" >"$RUNLOG" 2>&1 </dev/null &
for _ in $(seq 40); do
    sleep 0.5
    if grep -q "capture started" "$LOG" 2>/dev/null; then echo "Running. Click again to stop."; exit 0; fi
    if grep -q "ERROR" "$LOG" 2>/dev/null; then grep -m1 -A1 "ERROR" "$LOG" | sed 's/^[0-9:. ]*ERROR: //' | tr '\n' ' '; echo; exit 1; fi
    if ! pgrep -f "scripts/run.sh" >/dev/null; then sed 's/\x1b\[[0-9;]*m//g' "$RUNLOG" | tail -1; exit 1; fi
done
echo "Started, but the phone has not connected yet. Unlock the phone."
