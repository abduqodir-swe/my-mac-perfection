#!/bin/zsh
# DMG с окном «перетащи в Программы»: фон, места значков, значок диска.
#   scripts/dmg/make-dmg.sh <приложение.app> <выход.dmg> <имя тома>
# Окно 660×400, приложение слева, «Программы» справа, стрелка на фоне между ними.
set -euo pipefail
APP=$1; OUT=$2; VOL=$3
HERE=${0:A:h}
NAME=${APP:t}

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp "$HERE/background.tiff" "$STAGE/.background/background.tiff"
RW=$(mktemp -u).dmg
hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$RW" >/dev/null
rm -rf "$STAGE"
MNT=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk -F'\t' '/\/Volumes\// {print $NF}')

# Вид окна задаёт Finder (он пишет .DS_Store тома).
osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set w to container window
    set current view of w to icon view
    set toolbar visible of w to false
    set statusbar visible of w to false
    set the bounds of w to {200, 120, 860, 520}
    set o to the icon view options of w
    set arrangement of o to not arranged
    set icon size of o to 128
    set text size of o to 13
    set background picture of o to (POSIX file "$MNT/.background/background.tiff" as alias)
    set position of item "$NAME" of w to {165, 190}
    set position of item "Applications" of w to {495, 190}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
sync
SetFile -a V "$MNT/.background" 2>/dev/null || true
# Значок диска — после Finder: при настройке окна он убирает .VolumeIcon.icns.
if [[ -f "$APP/Contents/Resources/AppIcon.icns" ]]; then
  cp "$APP/Contents/Resources/AppIcon.icns" "$MNT/.VolumeIcon.icns"
  SetFile -a V "$MNT/.VolumeIcon.icns"
  SetFile -a C "$MNT"
fi
sync
hdiutil detach "$MNT" -quiet
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT" >/dev/null
rm -f "$RW"
echo "DMG: $OUT"
