#!/bin/bash
# Create or import a trusted local Code Signing identity so rebuilds keep TCC permissions.
set -euo pipefail

name=${MACOS_CODESIGN_IDENTITY:-RustDesk Local Dev}
keychain=${1:-"$HOME/Library/Keychains/login.keychain-db"}

if grep -Fq "\"$name\"" < <(security find-identity -v -p codesigning 2>/dev/null); then
    echo "Code signing identity \"$name\" already exists."
    exit 0
fi

tmp=$(mktemp -d)
chmod 700 "$tmp"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $name
[ ext ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

pass=$(openssl rand -hex 16)
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
if ! openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -passout "pass:$pass" -out "$tmp/dev.p12" 2>/dev/null; then
    openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
        -passout "pass:$pass" -out "$tmp/dev.p12" 2>/dev/null
fi

security import "$tmp/dev.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign
security add-trusted-cert -p codeSign -k "$keychain" "$tmp/cert.pem"
security find-identity -v -p codesigning | grep -F "\"$name\""
