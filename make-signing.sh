#!/bin/zsh
# Makes a signing identity that stays the same from build to build. With it, macOS keeps the
# permissions you gave CSS (microphone, sound capture) instead of asking again after every rebuild.
# Everything it makes stays in build/signing. Delete that folder to go back to ad hoc signing.
set -e
cd "${0:A:h}"
DIR="$PWD/build/signing"
KEYCHAIN="$DIR/css.keychain-db"
NAME="CSS Local Signing"
if [[ -f "$KEYCHAIN" ]]; then echo "Already made: $KEYCHAIN"; exit 0; fi
mkdir -p "$DIR"
trap 'rm -rf "$DIR"' ZERR      # Half an identity would look like a finished one next time.
chmod 700 "$DIR"
PASS=$(/usr/bin/openssl rand -hex 16)
print -r -- "$PASS" > "$DIR/password"
chmod 600 "$DIR/password"
cat > "$DIR/cert.conf" <<C
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
# The Mac's own openssl writes the older file format that "security import" can read.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cert.conf" \
  -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
  -out "$DIR/identity.p12" -passout "pass:$PASS"
security create-keychain -p "$PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"
security unlock-keychain -p "$PASS" "$KEYCHAIN"
security import "$DIR/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASS" "$KEYCHAIN" >/dev/null
rm -f "$DIR/key.pem" "$DIR/identity.p12" "$DIR/cert.conf"
echo "Made $KEYCHAIN"
