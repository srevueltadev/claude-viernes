#!/bin/sh
# Creates a local self-signed code signing certificate ("Touchbar Claude Local") in your login
# keychain, so macOS keeps the Accessibility permission when you rebuild the app.
# Only needed if you don't have an Apple Development certificate. Run it once, then ./build.sh.
# The first build asks to let codesign use the key: enter your password and choose "Always Allow".
set -e
if security find-identity -p codesigning 2>/dev/null | grep -q '"Touchbar Claude Local"'; then
  echo "The Touchbar Claude Local certificate already exists."; exit 0
fi
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
cat > "$D/cfg" <<'EOF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Touchbar Claude Local
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$D/k.pem" -out "$D/c.pem" -days 3650 -config "$D/cfg" 2>/dev/null
P=$(openssl rand -hex 12)
openssl pkcs12 -export -legacy -inkey "$D/k.pem" -in "$D/c.pem" -out "$D/id.p12" -passout "pass:$P" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$D/k.pem" -in "$D/c.pem" -out "$D/id.p12" -passout "pass:$P"
security import "$D/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$P" -T /usr/bin/codesign
echo "Done. Now run ./build.sh"
