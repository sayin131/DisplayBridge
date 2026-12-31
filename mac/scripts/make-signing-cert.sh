#!/bin/bash
# Creates a self-signed code-signing certificate called "DisplayBridge Local" in your login keychain.
#
# Why: macOS ties the Screen Recording and Accessibility permissions to the app's signature. Without a
# certificate the app is signed ad hoc, its signature changes on every rebuild, and macOS forgets the
# permissions each time. With this certificate the signature stays the same across rebuilds.
#
# It is only used by host-mac/Makefile to sign the DisplayBridge.app you build on this Mac. It is not trusted
# for anything else. Remove it any time: Keychain Access → login → My Certificates → "DisplayBridge Local".
set -euo pipefail
NAME="DisplayBridge Local"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -q "\"$NAME\""; then
    echo "\"$NAME\" already exists in your keychain."; exit 0
fi

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cert.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" -extensions ext \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
pass="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -out "$tmp/id.p12" -passout "pass:$pass"
# -T /usr/bin/codesign lets codesign use the key without a keychain prompt on every build.
security import "$tmp/id.p12" -k "$KEYCHAIN" -P "$pass" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in your login keychain."
