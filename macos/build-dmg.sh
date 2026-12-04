#!/bin/bash
# macos/build-dmg.sh — gera o BibliotecaCURA.dmg assinado e notarizado.
#
# Roda NO MAC (osacompile, codesign, notarytool e hdiutil so existem la), com:
#   - o certificado "Developer ID Application: ... (TEAM)" no chaveiro;
#   - o perfil de notarizacao guardado uma vez com
#       xcrun notarytool store-credentials cura-notary --apple-id <e-mail> --team-id <TEAM>
#
# Uso, da raiz do repositorio:   ./macos/build-dmg.sh
# Resultado:                     macos/dist/BibliotecaCURA.dmg
#
# Variaveis opcionais: CURA_TEAM_ID (padrao 2DM9A66GB3), CURA_NOTARY_PROFILE
# (padrao cura-notary), CURA_SIGN_ID (nome exato da identidade, pula a busca),
# CURA_APP_VERSION (padrao 1.0.0).
#
# O app e um bootstrapper fino: baixa o install.sh da release latest a cada
# execucao. So precisa gerar um DMG novo quando mudar algo em macos/.
# bash 3.2 (o do macOS).
set -euo pipefail

MACOS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$MACOS_DIR/.." && pwd)"
TEAM_ID="${CURA_TEAM_ID:-2DM9A66GB3}"
PERFIL="${CURA_NOTARY_PROFILE:-cura-notary}"
APP_NOME="Instalar Biblioteca CURA"
APP_ID="com.cura.biblioteca.instalador"
APP_VERSAO="${CURA_APP_VERSION:-1.0.0}"
VOLUME="Biblioteca CURA"
DIST="$MACOS_DIR/dist"
TRAB="$DIST/trabalho"
APP="$TRAB/$APP_NOME.app"
DMG="$DIST/BibliotecaCURA.dmg"

passo() { printf '\n==> %s\n' "$1"; }
falha() { printf '\nERRO: %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------------------
passo "conferindo o ambiente"
[ "$(uname -s)" = "Darwin" ] || falha "este script roda no Mac."
for c in osacompile codesign hdiutil xcrun sips iconutil ditto security spctl plutil; do
  command -v "$c" >/dev/null 2>&1 || falha "comando '$c' não encontrado (Xcode instalado?)."
done

ID="${CURA_SIGN_ID:-}"
if [ -z "$ID" ]; then
  ID="$(security find-identity -v -p codesigning \
    | sed -n 's/.*"\(Developer ID Application: .*('"$TEAM_ID"')\)".*/\1/p' | head -1)"
fi
[ -n "$ID" ] || falha "não achei 'Developer ID Application: ... ($TEAM_ID)' no chaveiro. confira com: security find-identity -v -p codesigning"
printf 'identidade: %s\n' "$ID"

xcrun notarytool history --keychain-profile "$PERFIL" >/dev/null 2>&1 \
  || falha "perfil de notarização '$PERFIL' não funciona. guarde de novo com: xcrun notarytool store-credentials $PERFIL --apple-id <e-mail> --team-id $TEAM_ID"
printf 'perfil de notarização: %s (ok)\n' "$PERFIL"

# ---------------------------------------------------------------------------
passo "montando o app"
rm -rf "$DIST"
mkdir -p "$TRAB"
osacompile -o "$APP" "$MACOS_DIR/instalador.applescript"
RES="$APP/Contents/Resources"
PLIST="$APP/Contents/Info.plist"
cp "$MACOS_DIR/executar.sh" "$RES/executar.sh"
cp "$REPO/scripts/install.sh" "$RES/install.sh"

# icone: iconset a partir do PNG 1024 versionado
ICONSET="$TRAB/applet.iconset"
mkdir -p "$ICONSET"
for t in 16 32 128 256 512; do
  sips -z "$t" "$t" "$MACOS_DIR/icone-1024.png" --out "$ICONSET/icon_${t}x${t}.png" >/dev/null
  d=$((t * 2))
  sips -z "$d" "$d" "$MACOS_DIR/icone-1024.png" --out "$ICONSET/icon_${t}x${t}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/applet.icns"
# applets novos trazem o icone padrao tambem num Assets.car, que tem
# prioridade sobre o .icns: tira os dois pra valer o nosso
rm -f "$RES/Assets.car"
plutil -remove CFBundleIconName "$PLIST" >/dev/null 2>&1 || true

# plutil recebe o valor como argumento separado: espacos e acentos sem dor
pb() { plutil -replace "$1" -string "$2" "$PLIST"; }
pb CFBundleIdentifier "$APP_ID"
pb CFBundleName "Biblioteca CURA"
pb CFBundleDisplayName "$APP_NOME"
pb CFBundleShortVersionString "$APP_VERSAO"
pb CFBundleVersion "$APP_VERSAO"
pb CFBundleIconFile applet
pb LSMinimumSystemVersion 11.0
pb NSHumanReadableCopyright "© CURA"
# texto do pedido de acesso do macOS: o install.sh cria a pasta de
# organizacao do cura dentro dos Downloads
pb NSDownloadsFolderUsageDescription "A Biblioteca CURA cria a pasta de organização do método cura dentro dos seus Downloads."

# ---------------------------------------------------------------------------
passo "assinando o app"
xattr -cr "$APP"
codesign --force --options runtime --timestamp --sign "$ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

notarizar() {
  local arquivo="$1" saida status id
  printf 'enviando %s para a Apple (leva alguns minutos)...\n' "$(basename "$arquivo")"
  saida="$(xcrun notarytool submit "$arquivo" --keychain-profile "$PERFIL" --wait --output-format json 2>&1)" || true
  printf '%s\n' "$saida"
  status="$(printf '%s' "$saida" | sed -n 's/.*"status" *: *"\([^"]*\)".*/\1/p' | head -1)"
  id="$(printf '%s' "$saida" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1)"
  if [ "$status" != "Accepted" ]; then
    if [ -n "$id" ]; then
      xcrun notarytool log "$id" --keychain-profile "$PERFIL" || true
    fi
    falha "notarização de $(basename "$arquivo") não foi aceita (status: ${status:-desconhecido})."
  fi
}

passo "notarizando o app"
ditto -c -k --keepParent "$APP" "$TRAB/app.zip"
notarizar "$TRAB/app.zip"
xcrun stapler staple "$APP"
spctl -a -vv "$APP"

# ---------------------------------------------------------------------------
passo "gerando o DMG"
mkdir -p "$TRAB/volume"
ditto "$APP" "$TRAB/volume/$APP_NOME.app"
hdiutil create -volname "$VOLUME" -srcfolder "$TRAB/volume" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$ID" "$DMG"

passo "notarizando o DMG"
notarizar "$DMG"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl -a -vv -t open --context context:primary-signature "$DMG"

rm -rf "$TRAB"
passo "pronto"
printf '%s\n' "$DMG"
shasum -a 256 "$DMG"
printf '\n%s\n' "teste de verdade: suba o DMG num lugar qualquer, baixe pelo navegador e abra (arquivo gerado aqui não tem a marca de quarentena, então o Gatekeeper não é exercitado)."
