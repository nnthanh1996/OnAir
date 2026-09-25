#!/bin/sh
# Creates a self-signed code-signing certificate in the login keychain, once.
#
# Why: macOS remembers Keychain "Always Allow" and privacy permissions (Bluetooth, Speech
# Recognition, Automation) per code signature. The default ad-hoc signature changes on every
# build, so macOS asks again each time. Signing every build with this one certificate keeps
# the signature stable. It is only for this Mac; it is not trusted anywhere else.
set -e
NAME="${1:-watchClaw Local Signing}"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "Certificate “$NAME” already exists."
    exit 0
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/cert.conf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.conf" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -out "$WORK/cert.p12" -passout "pass:$PASS"
# -T: let codesign use the private key without asking every build.
security import "$WORK/cert.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created certificate “$NAME” in your login keychain."
