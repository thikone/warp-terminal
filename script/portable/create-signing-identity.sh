#!/usr/bin/env bash
#
# Create the self-made certificate that install-macos.sh signs Warp.app with.
# Run once per Mac.
#
# Without it the app is signed ad hoc, which makes every build a new app to macOS:
# permissions such as Full Disk Access have to be granted again after each update.
# With it, macOS recognises the next build as the same app.
#
# The private key is made here, goes into the login keychain and cannot be exported
# from it. Nothing is added to the trusted certificates, and it does not replace
# notarization: other Macs treat the app as before.
#
# To undo: delete "Warp Local Signing" in Keychain Access, under login.
#
# Usage: script/portable/create-signing-identity.sh [--keychain <file>]

set -euo pipefail

# Must match SIGN_NAME in install-macos.sh.
SIGN_NAME="Warp Local Signing"
KEYCHAIN=""

while [ $# -gt 0 ]; do
    case "$1" in
        --keychain) KEYCHAIN="${2:?--keychain needs a value}"; shift 2 ;;
        -h|--help)  sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)          echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ "$(uname -s)" = Darwin ] || { echo "This script is for macOS." >&2; exit 1; }
[ -n "$KEYCHAIN" ] || KEYCHAIN="$(security login-keychain | sed 's/^[[:space:]]*"//; s/"$//')"

# A second one of the same name would have a different key, and so undo the point.
if security find-identity -p codesigning "$KEYCHAIN" | grep -qF "\"$SIGN_NAME\""; then
    echo "\"$SIGN_NAME\" already exists in $KEYCHAIN. Nothing to do."
    exit 0
fi

umask 077
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

# The system's LibreSSL by path: OpenSSL 3 and later write a PKCS#12 file that
# "security import" cannot read. The password only covers the file until it is imported.
OPENSSL=/usr/bin/openssl
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASSWORD="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$SIGN_NAME" \
    -passout "pass:$PASSWORD" -out "$TMP/identity.p12"

# -x: the key cannot be exported. -T: only codesign may ask to use it.
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -x -T /usr/bin/codesign >/dev/null

security find-identity -p codesigning "$KEYCHAIN" | grep -qF "\"$SIGN_NAME\"" || {
    echo "The certificate was not found after importing it." >&2
    exit 1
}
echo "Created \"$SIGN_NAME\" in $KEYCHAIN, valid for 20 years."
echo "install-macos.sh uses it from now on."
