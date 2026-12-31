#!/bin/bash
# Builds "Extend to Phone.app" into /Applications: click to start, click again to stop.
# Uses only osacompile (part of macOS).
set -euo pipefail
source "$(dirname "$0")/env.sh"
DEST="${1:-/Applications}/Extend to Phone.app"
SRC="$(mktemp -t extend-launcher).applescript"
cat > "$SRC" <<APPLESCRIPT
set out to do shell script "/bin/bash '$ROOT/scripts/toggle.sh' 2>&1 || true"
display notification out with title "Extend to Phone"
APPLESCRIPT
rm -rf "$DEST"
osacompile -o "$DEST" "$SRC"
rm -f "$SRC"
cp "$ROOT/assets/AppIcon.icns" "$DEST/Contents/Resources/applet.icns"
# Show it as a background helper without a Dock bounce lingering.
/usr/libexec/PlistBuddy -c "Add :LSUIElement bool true" "$DEST/Contents/Info.plist" 2>/dev/null || true
codesign --force --sign - "$DEST" >/dev/null 2>&1 || true
green "installed: $DEST (Spotlight: \"Extend to Phone\")"
