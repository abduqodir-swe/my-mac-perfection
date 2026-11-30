#!/bin/zsh
# Сборка из командной строки.
#   scripts/build.sh            — dev-копия (Debug, local.mymacperfection.app.dev) в build/
#   scripts/build.sh release    — стабильная копия (Release, local.mymacperfection.app) в build/
#   scripts/build.sh install    — стабильная копия, затем замена в /Applications
#   scripts/build.sh run        — dev-копия, затем перезапуск
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=${1:-dev}
case $MODE in
  dev|run)         CONFIG=Debug;   NAME="My Mac Perfection Dev" ;;
  release|install) CONFIG=Release; NAME="My Mac Perfection" ;;
  *) echo "Неизвестный режим: $MODE"; exit 1 ;;
esac

xcodegen generate --quiet
mkdir -p build
LOG=build/xcodebuild.log
# Подпись: команда из MMP_TEAM или файла .team (в git не попадает). Без команды — ad-hoc,
# приложение запустится на этом Mac, но разрешения (Универсальный доступ и т. п.) сбросятся при пересборке.
TEAM=${MMP_TEAM:-$(cat .team 2>/dev/null || true)}
if [[ -n "$TEAM" ]]; then SIGN=(DEVELOPMENT_TEAM=$TEAM); else SIGN=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=); fi
if ! xcodebuild -project MyMacPerfection.xcodeproj -scheme MyMacPerfection -configuration $CONFIG \
  -derivedDataPath build/DerivedData -destination 'platform=macOS' \
  -skipPackagePluginValidation $SIGN build > $LOG 2>&1; then
  grep -E "error:" $LOG | sort -u | head -40
  echo "Сборка не удалась, полный лог: $PWD/$LOG"
  exit 1
fi
grep -E "warning: " $LOG | grep -E "MMPKit/Sources|App/Sources" | sort -u | head -20 || true

APP="build/DerivedData/Build/Products/$CONFIG/$NAME.app"
rm -rf "build/$NAME.app"
cp -R "$APP" "build/$NAME.app"
# Промежуточная копия в DerivedData не должна оставаться в LaunchServices: иначе Finder запускает
# расширение (пункты правого клика) из неё — старое, и наши пункты появляются с задержкой.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$LSR -u "$PWD/$APP" >/dev/null 2>&1 || true
codesign -dr - "build/$NAME.app" 2>&1 | tail -1
echo "OK: $PWD/build/$NAME.app"

case $MODE in
  run)
    pkill -x "$NAME" 2>/dev/null || true
    # Расширение Finder — тоже перезапустить, чтобы Finder взял новую версию.
    pkill -f "$NAME.app/Contents/PlugIns/FinderMenu.appex" 2>/dev/null || true
    sleep 0.5
    open "build/$NAME.app"
    ;;
  install)
    pkill -x "$NAME" 2>/dev/null || true
    sleep 0.5
    rm -rf "/Applications/$NAME.app"
    cp -R "build/$NAME.app" "/Applications/$NAME.app"
    echo "Установлено: /Applications/$NAME.app"
    ;;
esac
