#!/usr/bin/env bash
# One-time setup: create a stable self-signed code-signing identity so each
# widget rebuild reuses the same signature. Without this, ad-hoc signing
# produces a fresh cdhash per build and macOS Accessibility (TCC) treats every
# build as a "different app", forcing the user to re-grant permission.
set -euo pipefail

CERT_NAME="AirPrompt Local Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if /usr/bin/security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_NAME"; then
  echo "Identity already present: $CERT_NAME"
  exit 0
fi

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

cat > "$TMPDIR/cert.cnf" <<EOF
[req]
distinguished_name = req_dn
prompt = no
x509_extensions = v3
[req_dn]
CN = $CERT_NAME
[v3]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

/opt/homebrew/bin/openssl req -x509 -newkey rsa:2048 \
  -keyout "$TMPDIR/key.pem" -out "$TMPDIR/cert.pem" \
  -days 3650 -nodes -config "$TMPDIR/cert.cnf" -extensions v3 \
  -subj "/CN=$CERT_NAME" >/dev/null 2>&1 || \
/usr/bin/openssl req -x509 -newkey rsa:2048 \
  -keyout "$TMPDIR/key.pem" -out "$TMPDIR/cert.pem" \
  -days 3650 -nodes -config "$TMPDIR/cert.cnf" -extensions v3 \
  -subj "/CN=$CERT_NAME" >/dev/null 2>&1

/opt/homebrew/bin/openssl pkcs12 -export \
  -inkey "$TMPDIR/key.pem" -in "$TMPDIR/cert.pem" \
  -out "$TMPDIR/identity.p12" -name "$CERT_NAME" \
  -password pass:airprompt -legacy >/dev/null 2>&1 || \
/usr/bin/openssl pkcs12 -export \
  -inkey "$TMPDIR/key.pem" -in "$TMPDIR/cert.pem" \
  -out "$TMPDIR/identity.p12" -name "$CERT_NAME" \
  -password pass:airprompt >/dev/null 2>&1

/usr/bin/security import "$TMPDIR/identity.p12" -k "$KEYCHAIN" \
  -P airprompt -A -T /usr/bin/codesign -T /usr/bin/security

# Make the private key accessible to codesign without per-build prompts. This
# requires the keychain password. If it prompts and you cancel, codesign will
# still work but you'll see "allow access" dialogs once per build.
/usr/bin/security set-key-partition-list \
  -S apple-tool:,apple:,codesign:,unsigned: \
  -k "$(/usr/bin/security default-keychain | tr -d '\"' | xargs basename | sed 's/.keychain-db//')" \
  "$KEYCHAIN" >/dev/null 2>&1 || true

echo "Created identity: $CERT_NAME"
/usr/bin/security find-identity -v -p codesigning "$KEYCHAIN" | grep "$CERT_NAME" || true
