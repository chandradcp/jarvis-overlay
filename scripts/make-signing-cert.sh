#!/usr/bin/env bash
# Create a stable self-signed codesigning identity named "Jarvis Dev".
# A stable identity keeps Accessibility / Microphone TCC grants across rebuilds.
set -euo pipefail

NAME="Jarvis Dev"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -F "$NAME" >/dev/null 2>&1; then
  echo "Codesigning identity already present:"
  security find-identity -v -p codesigning | grep -F "$NAME"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/jarvis-cert.cnf" <<'EOF'
[req]
distinguished_name = req_distinguished_name
prompt = no
x509_extensions = codesign_ext

[req_distinguished_name]
CN = Jarvis Dev
O = Jarvis Local
OU = Development
C = US

[codesign_ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 \
  -keyout "$TMP/key.pem" \
  -out "$TMP/cert.pem" \
  -days 3650 -nodes \
  -config "$TMP/jarvis-cert.cnf"

openssl pkcs12 -export \
  -out "$TMP/cert.p12" \
  -inkey "$TMP/key.pem" \
  -in "$TMP/cert.pem" \
  -passout pass:jarvis-dev \
  -name "$NAME"

security import "$TMP/cert.p12" \
  -k "$KEYCHAIN" \
  -P jarvis-dev \
  -T /usr/bin/codesign \
  -T /usr/bin/security \
  -T /usr/bin/productsign

# Allow codesign to use the key without a GUI prompt in agent/CI sessions.
security set-key-partition-list \
  -S apple-tool:,apple:,codesign: \
  -s -k "" \
  "$KEYCHAIN" >/dev/null 2>&1 || true

echo "Imported codesigning identity '$NAME'."
echo "If macOS asks for your login password, click Always Allow for /usr/bin/codesign — Allow will prompt on every rebuild."
security find-identity -p codesigning | grep -F "$NAME" || {
  echo "warning: identity imported but not yet visible to codesign; open Keychain Access and set Trust → Code Signing: Always Trust for 'Jarvis Dev'." >&2
}
