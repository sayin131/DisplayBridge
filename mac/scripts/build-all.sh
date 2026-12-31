#!/bin/bash
# Builds host-mac/build/DisplayBridge.app and the release APK.
set -euo pipefail
source "$(dirname "$0")/env.sh"

echo "== Mac host"
make -C "$ROOT/host-mac"

echo "== Android client"
[ -x "${JAVA_HOME:-}/bin/java" ] || { red "No JDK 17 found: see ./scripts/check-setup.sh"; exit 1; }
cd "$ROOT/client-android"
if [ ! -f local.keystore ]; then
    echo "creating local signing key client-android/local.keystore (git-ignored)"
    "$JAVA_HOME/bin/keytool" -genkeypair -keystore local.keystore -storepass displaybridge -keypass displaybridge \
        -alias displaybridge -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=DisplayBridge Local" >/dev/null 2>&1
fi
./gradlew --quiet :app:assembleRelease
green "built $APK_BUILT"
