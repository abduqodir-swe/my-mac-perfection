#!/bin/zsh
# Релиз для клиентов: стабильная сборка с подписью Developer ID → DMG → нотаризация → «скрепка».
#   scripts/release.sh             — собрать, подписать, нотаризовать, сделать build/release/My Mac Perfection <версия>.dmg
#   scripts/release.sh --no-notary — то же без нотаризации (проверить сборку и DMG)
# Нужно один раз:
#   • сертификат «Developer ID Application» в связке ключей (Xcode → Settings → Accounts → Manage Certificates → +);
#   • профиль нотаризации: xcrun notarytool store-credentials notary --apple-id <почта> --team-id <команда>
#     (пароль — app-specific password с appleid.apple.com, вводится в окне команды).
# Имя профиля можно сменить: MMP_NOTARY=<имя>. Команда — из .team или MMP_TEAM.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=1
[[ "${1:-}" == "--no-notary" ]] && NOTARIZE=0
TEAM=${MMP_TEAM:-$(cat .team 2>/dev/null || true)}
PROFILE=${MMP_NOTARY:-notary}
IDENTITY=${MMP_IDENTITY:-"Developer ID Application"}
NAME="My Mac Perfection"
VERSION=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml | head -1)
OUT=build/release
LOG=$OUT/xcodebuild.log

[[ -n "$TEAM" ]] || { echo "Нет команды разработчика: положи её ID в файл .team"; exit 1; }
security find-identity -v -p codesigning | grep -q "$IDENTITY" || {
  echo "Нет сертификата «$IDENTITY» в связке ключей (см. начало скрипта)"; exit 1; }
if (( NOTARIZE )); then
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || {
    echo "Нет профиля нотаризации «$PROFILE» (см. начало скрипта)"; exit 1; }
fi

rm -rf $OUT && mkdir -p $OUT
xcodegen generate --quiet
echo "Сборка $NAME $VERSION…"
xcodebuild -project MyMacPerfection.xcodeproj -scheme MyMacPerfection -configuration Release \
  -derivedDataPath build/DerivedData-release -destination 'platform=macOS' -skipPackagePluginValidation \
  DEVELOPMENT_TEAM=$TEAM CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual \
  OTHER_CODE_SIGN_FLAGS="--timestamp" build > $LOG 2>&1 || { grep -E "error:" $LOG | sort -u | head -20; exit 1; }

APP="$OUT/$NAME.app"
cp -R "build/DerivedData-release/Build/Products/Release/$NAME.app" "$APP"

# Вложенный код, который Xcode кладёт как ресурс (адаптер «Сейчас играет»), сам не подписывается —
# подписываем изнутри наружу, затем заново всё приложение с его правами.
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
find "$APP/Contents/Resources" -type f -perm +111 | while read -r f; do
  file -b "$f" | grep -q "Mach-O" && sign "$f"
done
find "$APP/Contents/Resources" -name "*.framework" -type d -prune | while read -r f; do sign "$f"; done
[[ -d "$APP/Contents/Resources/$NAME.saver" ]] && sign "$APP/Contents/Resources/$NAME.saver"
for ext in "$APP"/Contents/PlugIns/*.appex(N); do
  sign --entitlements FinderMenu/FinderMenu.entitlements "$ext"
done
sign --entitlements App/Resources/MyMacPerfection.entitlements "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait | tee -a $OUT/notary.log
  grep -q "status: Accepted" $OUT/notary.log || { echo "Нотаризация не прошла, подробности: xcrun notarytool log <id> --keychain-profile $PROFILE"; exit 1; }
}

if (( NOTARIZE )); then
  echo "Нотаризация приложения…"
  ditto -c -k --keepParent "$APP" "$OUT/app.zip"
  notarize "$OUT/app.zip"
  xcrun stapler staple "$APP"
  rm "$OUT/app.zip"
fi

# DMG: приложение и ярлык «Программы» — перетащить и готово.
DMG="$OUT/$NAME $VERSION.dmg"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if (( NOTARIZE )); then
  echo "Нотаризация DMG…"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
  spctl -a -t exec -v "$APP"
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "Готово: $PWD/$DMG"
