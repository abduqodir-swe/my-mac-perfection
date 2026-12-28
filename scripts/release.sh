#!/bin/zsh
# Релиз для клиентов: стабильная сборка с подписью Developer ID → DMG → нотаризация → «скрепка».
#   scripts/release.sh             — собрать, подписать, нотаризовать, сделать build/release/My Mac Perfection <версия>.dmg
#   scripts/release.sh --no-notary — то же без нотаризации (пробные релизы; запись в ленту остаётся)
#   scripts/release.sh --no-feed   — не дописывать релиз в ленту обновлений appcast.xml (проверить сборку и DMG);
#                                    флаги сочетаются. Записать в другой файл ленты: MMP_FEED=<файл>.
# Нужно один раз:
#   • сертификат «Developer ID Application» в связке ключей (Xcode → Settings → Accounts → Manage Certificates → +);
#   • профиль нотаризации: xcrun notarytool store-credentials notary --apple-id <почта> --team-id <команда>
#     (пароль — app-specific password с appleid.apple.com, вводится в окне команды).
# Имя профиля можно сменить: MMP_NOTARY=<имя>. Команда — из .team или MMP_TEAM.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=1
FEED_WRITE=1
for arg in "$@"; do
  case $arg in
    --no-notary) NOTARIZE=0 ;;
    --no-feed) FEED_WRITE=0 ;;
    *) echo "Неизвестный флаг: $arg (есть --no-notary и --no-feed)"; exit 1 ;;
  esac
done
TEAM=${MMP_TEAM:-$(cat .team 2>/dev/null || true)}
PROFILE=${MMP_NOTARY:-notary}
IDENTITY=${MMP_IDENTITY:-"Developer ID Application"}
NAME="My Mac Perfection"
VERSION=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml | head -1)
# Метка релиза (тег без «v»): MMP_LABEL=0.9.0-beta.3; по умолчанию — версия.
LABEL=${MMP_LABEL:-$VERSION}
BUILD=${MMP_BUILD:-$(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\(.*\)"/\1/p' project.yml | head -1)}
FEED=${MMP_FEED:-appcast.xml}
OUT=build/release
LOG=$OUT/xcodebuild.log

[[ -n "$TEAM" ]] || { echo "Нет команды разработчика: положи её ID в файл .team"; exit 1; }
security find-identity -v -p codesigning | grep -q "$IDENTITY" || {
  echo "Нет сертификата «$IDENTITY» в связке ключей (см. начало скрипта)"; exit 1; }
# Номер сборки, который уже есть в ленте, Sparkle не покажет как обновление — проверяем до сборки и нотаризации.
if (( FEED_WRITE )) && [[ -f $FEED ]] && grep -q "<sparkle:version>$BUILD</sparkle:version>" $FEED; then
  echo "Сборка $BUILD уже есть в $FEED — подними CURRENT_PROJECT_VERSION (или MMP_BUILD), либо запусти с --no-feed"; exit 1
fi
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
  OTHER_CODE_SIGN_FLAGS="--timestamp" ${MMP_BUILD:+CURRENT_PROJECT_VERSION=$MMP_BUILD} build > $LOG 2>&1 || { grep -E "error:" $LOG | sort -u | head -20; exit 1; }

APP="$OUT/$NAME.app"
cp -R "build/DerivedData-release/Build/Products/Release/$NAME.app" "$APP"
# Классы без явного deinit роняют приложение на macOS 15 — такую сборку не выпускаем.
scripts/check-deinit.sh "$APP"

# Вложенный код, который Xcode кладёт как ресурс (адаптер «Сейчас играет»), сам не подписывается —
# подписываем изнутри наружу, затем заново всё приложение с его правами.
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
find "$APP/Contents/Resources" -type f -perm +111 | while read -r f; do
  file -b "$f" | grep -q "Mach-O" && sign "$f"
done
find "$APP/Contents/Resources" -name "*.framework" -type d -prune | while read -r f; do sign "$f"; done
[[ -d "$APP/Contents/Resources/$NAME.saver" ]] && sign "$APP/Contents/Resources/$NAME.saver"
# Sparkle: его помощники подписаны авторами Sparkle — переподписываем своим сертификатом.
FW="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d $FW ]]; then
  sign "$FW/Versions/B/XPCServices/Installer.xpc"
  sign --preserve-metadata=entitlements "$FW/Versions/B/XPCServices/Downloader.xpc"
  sign "$FW/Versions/B/Autoupdate"
  sign "$FW/Versions/B/Updater.app"
  sign "$FW"
fi
for ext in "$APP"/Contents/PlugIns/*.appex(N); do
  sign --entitlements FinderMenu/FinderMenu.entitlements "$ext"
done
sign --entitlements App/Resources/MyMacPerfection.entitlements "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"

# Свой лог на каждую отправку: в общем логе «Accepted» от приложения скрыл бы отказ по DMG.
notarize() {
  local log="$OUT/notary-${1:t:r}.log"
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait | tee $log
  grep -q "status: Accepted" $log || { echo "Нотаризация не прошла ($log), подробности: xcrun notarytool log <id> --keychain-profile $PROFILE"; exit 1; }
}

if (( NOTARIZE )); then
  echo "Нотаризация приложения…"
  ditto -c -k --keepParent "$APP" "$OUT/app.zip"
  notarize "$OUT/app.zip"
  xcrun stapler staple "$APP"
  rm "$OUT/app.zip"
fi

# DMG: окно «перетащи в Программы» с фоном, местами значков и значком диска.
DMG="$OUT/MyMacPerfection-$LABEL.dmg"
scripts/dmg/make-dmg.sh "$APP" "$DMG" "$NAME ${LABEL//-/ }"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if (( NOTARIZE )); then
  echo "Нотаризация DMG…"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
  spctl -a -t exec -v "$APP"
fi

(cd $OUT && shasum -a 256 "${DMG:t}" | tee "${DMG:t}.sha256")
if (( ! FEED_WRITE )); then
  echo "Готово: $PWD/$DMG"
  echo "Лента обновлений не тронута (--no-feed)."
  exit 0
fi
# Лента обновлений: заметки — build/release-notes.md, если есть (их же берёт релиз на GitHub).
NOTES=(); [[ -f build/release-notes.md ]] && NOTES=(build/release-notes.md)
MMP_FEED=$FEED scripts/appcast.sh "$DMG" "v$LABEL" $NOTES
echo "Готово: $PWD/$DMG"
echo "Дальше: закоммить $FEED → scripts/publish.sh push →"
echo "  gh release create v$LABEL -R abduqodir-swe/my-mac-perfection --prerelease --notes-file build/release-notes.md $DMG $DMG.sha256"
