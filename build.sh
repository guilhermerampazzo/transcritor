#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Transcritor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework ApplicationServices -framework CryptoKit -lsqlite3 \
  Sources/Transcritor/*.swift -o "$APP/Contents/MacOS/Transcritor"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
cp Packaging/Resources/AppIcon.icns Packaging/Resources/StatusIcon.png Packaging/Resources/StatusIcon@2x.png "$APP/Contents/Resources/"

# Assinatura estável: se houver identidade Apple Development/Developer ID no Keychain, usa ela.
# O requisito designado fica baseado no certificado + bundle id, então o TCC mantém
# Acessibilidade e Acesso Total ao Disco entre atualizações. Sem identidade, cai para ad hoc.
IDENTITY="${TRANSCRITOR_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}' || true)
fi
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
  echo "Assinado com: $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Aviso: nenhuma identidade Apple encontrada; usando assinatura ad hoc (permissões podem precisar ser reativadas a cada build)."
fi
echo "OK: $APP"
