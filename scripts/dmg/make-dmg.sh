#!/bin/zsh
# DMG с окном «перетащи в Программы»: фон, места значков, значок диска.
#   scripts/dmg/make-dmg.sh <приложение.app> <выход.dmg> <имя тома>
# Окно 660×400, приложение слева, «Программы» справа, стрелка на фоне между ними (settings.py).
# Вид окна пишет dmgbuild (MIT): Finder в macOS 27 через AppleScript фон не сохраняет.
# Первый запуск ставит его в build/tools/dmgbuild-venv.
set -euo pipefail
APP=${1:A}; OUT=${2:A}; VOL=$3
HERE=${0:A:h}
VENV=$HERE/../../build/tools/dmgbuild-venv

if [[ ! -x $VENV/bin/dmgbuild ]]; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install -q "dmgbuild==2.0.0"
fi

ICON=$APP/Contents/Resources/AppIcon.icns
[[ -f $ICON ]] || ICON=""
"$VENV/bin/dmgbuild" -s "$HERE/settings.py" -D app="$APP" -D icon="$ICON" -D settings="$HERE/settings.py" "$VOL" "$OUT" >/dev/null
echo "DMG: $OUT"
