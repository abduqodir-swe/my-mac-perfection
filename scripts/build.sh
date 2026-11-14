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
if ! xcodebuild -project MyMacPerfection.xcodeproj -scheme MyMacPerfection -configuration $CONFIG \
  -derivedDataPath build/DerivedData -destination 'platform=macOS' \
  -skipPackagePluginValidation build > $LOG 2>&1; then
  grep -E "error:" $LOG | sort -u | head -40
  echo "Сборка не удалась, полный лог: $PWD/$LOG"
  exit 1
fi
grep -E "warning: " $LOG | grep -E "MMPKit/Sources|App/Sources" | sort -u | head -20 || true

APP="build/DerivedData/Build/Products/$CONFIG/$NAME.app"
rm -rf "build/$NAME.app"
cp -R "$APP" "build/$NAME.app"
codesign -dr - "build/$NAME.app" 2>&1 | tail -1
echo "OK: $PWD/build/$NAME.app"

case $MODE in
  run)
    pkill -x "$NAME" 2>/dev/null || true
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
