#!/usr/bin/env bash
# Create one private identity for local builds. Only its public fingerprint is
# stored outside the login keychain. Never silently replace a missing identity.
set -euo pipefail
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
name="AirPrompt Local Dev"
keychain="$HOME/Library/Keychains/login.keychain-db"
support="$HOME/Library/Application Support/Air Prompt"
pin="$support/signing-identity.sha1"

identities() {
  security find-identity -p codesigning "$keychain" |
    awk -F'"' -v name="$name" '/Valid identities only/ {exit} $2==name {split($1,a," "); print a[2]}'
}

existing="$(identities)"
if [[ -f "$pin" ]]; then
  fingerprint="$(cat "$pin")"
  if [[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] && grep -Fxq "$fingerprint" <<<"$existing"; then
    echo "Air Prompt signing identity already configured."
    exit 0
  fi
  echo "Restore the original Air Prompt signing identity in the login keychain." >&2
  exit 1
fi

if [[ -z "$existing" ]]; then
  if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "An Air Prompt certificate exists without a matching signing key. Restore the original key." >&2
    exit 1
  fi
  work="$(mktemp -d)"
  trap 'rm -r "$work"' EXIT
  cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = req_dn
prompt = no
x509_extensions = v3
[req_dn]
CN = $name
[v3]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes -config "$work/cert.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/generation.log"
  pass="$(openssl rand -hex 32)"
  openssl pkcs12 -export -name "$name" -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/identity.p12" -passout stdin <<<"$pass"
  security import "$work/identity.p12" -k "$keychain" -x -P "$pass" -T /usr/bin/codesign
  unset pass
  existing="$(identities)"
fi
if ! [[ "$existing" =~ ^[[:xdigit:]]{40}$ ]]; then
  echo "Expected one Air Prompt signing identity in the login keychain." >&2
  exit 1
fi
mkdir -p "$support"
printf '%s\n' "$existing" > "$pin"
echo "Air Prompt signing identity configured."
