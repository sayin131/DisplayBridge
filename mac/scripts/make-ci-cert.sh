#!/bin/bash
# Run ONCE on your Mac. Makes the certificate GitHub uses to sign every build, so macOS
# keeps permissions across updates. The key goes only into your repo's Actions secrets.
set -euo pipefail
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cert.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = DisplayBridge Local
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" -extensions ext \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
pass="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -name "DisplayBridge Local" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -out "$tmp/id.p12" -passout "pass:$pass"
echo "Open: https://github.com/sayin131/DisplayBridge/settings/secrets/actions/new"
base64 -i "$tmp/id.p12" | tr -d '\n' | pbcopy
read -r -p "Create secret MAC_CERT_P12, paste (Cmd+V), save. Then press Return."
printf '%s' "$pass" | pbcopy
read -r -p "Create secret MAC_CERT_PASSWORD, paste, save. Then press Return."
printf '' | pbcopy
echo "Done."
