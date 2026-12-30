#!/bin/zsh
set -euo pipefail

CERT_NAME="${1:-HoverClip Local Dev}"
TMP_DIR="$(mktemp -d /tmp/hoverclip-cert.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

if security find-certificate -c "$CERT_NAME" ~/Library/Keychains/login.keychain-db >/dev/null 2>&1; then
  echo "Certificate '$CERT_NAME' already exists in login keychain."
else
  echo "[1/3] Generating 10-year self-signed Code Signing certificate '$CERT_NAME'..."
  openssl req -x509 -newkey rsa:2048 -days 3650 \
    -keyout "$TMP_DIR/dev.key" -out "$TMP_DIR/dev.crt" -nodes \
    -subj "/CN=${CERT_NAME}" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=codeSigning" 2>/dev/null

  echo "[2/3] Exporting PKCS#12 and importing into login keychain..."
  openssl pkcs12 -export -legacy \
    -in "$TMP_DIR/dev.crt" -inkey "$TMP_DIR/dev.key" \
    -out "$TMP_DIR/dev.p12" -password pass:hoverclip

  security import "$TMP_DIR/dev.p12" \
    -k ~/Library/Keychains/login.keychain-db \
    -P hoverclip \
    -T /usr/bin/codesign
fi

echo "[3/3] Next one-time step in Keychain Access:"
echo "  1. Open 'Keychain Access' (钥匙串访问) -> login (登录) -> Certificates (我的证书)"
echo "  2. Double-click '${CERT_NAME}' -> expand Trust (信任) -> set Code Signing (代码签名) to Always Trust (始终信任)"
echo "  3. Run: tccutil reset Accessibility com.hoverclip.app && ./scripts/build_app.sh --install"
echo "After granting Accessibility once, all future rebuilds will keep permission automatically."
