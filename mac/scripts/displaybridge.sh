#!/bin/bash
# Runs the DisplayBridge.app CLI via `open`, so macOS applies Screen Recording / Accessibility
# permissions to DisplayBridge.app (launching the binary directly from Terminal would use
# Terminal's permissions instead). Output is shown here and kept in ~/Library/Logs/DisplayBridge/host.log.
# Usage: scripts/displaybridge.sh <run|display|selftest|doctor> [options]
set -euo pipefail
source "$(dirname "$0")/env.sh"
[ -d "$APP" ] || { red "DisplayBridge.app not built: run ./scripts/build-all.sh"; exit 1; }
BIN="$APP/Contents/MacOS/displaybridge"
LOG="$HOME/Library/Logs/DisplayBridge/host.log"
mkdir -p "$(dirname "$LOG")"
: > "$LOG"

open -W -n -a "$APP" --stdout "$LOG" --stderr "$LOG" --args "$@" &
OPEN_PID=$!
tail -n +1 -f "$LOG" &
TAIL_PID=$!

stop_host() {
    pkill -INT -f "^$BIN" 2>/dev/null || true
    for _ in $(seq 50); do pgrep -f "^$BIN" >/dev/null || break; sleep 0.1; done # let it clean up
}
trap stop_host INT TERM
while kill -0 "$OPEN_PID" 2>/dev/null; do wait "$OPEN_PID" 2>/dev/null || true; done
while pgrep -f "^$BIN" >/dev/null; do sleep 0.2; done
sleep 0.2
kill "$TAIL_PID" 2>/dev/null || true
