#!/bin/zsh
# Дописать релиз в ленту обновлений appcast.xml (её читает встроенный Sparkle у всех пользователей).
#   scripts/appcast.sh <файл.dmg> <тег, напр. v0.9.0-beta.3> [заметки.md]
# DMG подписывается ключом обновлений из связки ключей (Sparkle generate_keys).
# Лента начинает действовать, когда appcast.xml попал в публичный репо (scripts/publish.sh push),
# а DMG загружен в релиз с этим тегом.
set -euo pipefail
cd "$(dirname "$0")/.."
DMG=${1:?dmg}; TAG=${2:?tag}; NOTES=${3:-}
REPO=abduqodir-swe/my-mac-perfection
FEED=${MMP_FEED:-appcast.xml}   # для проверки можно писать в другой файл
BIN=build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
[[ -x $BIN/sign_update ]] || BIN=build/DerivedData-release/SourcePackages/artifacts/sparkle/Sparkle/bin
[[ -x $BIN/sign_update ]] || { echo "Нет sign_update: сначала собери проект (scripts/build.sh)"; exit 1; }

# Версии берём из самого приложения внутри DMG.
MNT=$(hdiutil attach -nobrowse -noautoopen -readonly "$DMG" 2>/dev/null | awk -F'\t' '/\/Volumes\// {print $NF}')
[[ -n $MNT ]] || { echo "Не удалось подключить $DMG"; exit 1; }
# Ошибка ниже (нет плиста, нет ключа) не должна оставить диск подключённым.
trap 'hdiutil detach "$MNT" -quiet || true' EXIT
PLIST=$(ls -d "$MNT"/*.app/Contents/Info.plist | head -1)
SHORT=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$PLIST")
MINOS=$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" "$PLIST")
hdiutil detach "$MNT" -quiet
trap - EXIT

SIG=$($BIN/sign_update "$DMG")   # sparkle:edSignature="…" length="…"
FILE=${DMG:t}
URL="${MMP_DOWNLOAD_BASE:-https://github.com/$REPO/releases/download/$TAG}/$FILE"
DATE=$(LC_ALL=en_US.UTF-8 date -u "+%a, %d %b %Y %H:%M:%S +0000")
TITLE="${TAG#v}"
DESC=""
if [[ -n $NOTES ]]; then
  # Простой markdown → HTML: строки «- …» в список, остальные абзацами.
  DESC=$(python3 -I - "$NOTES" <<'EOF'
import html, re, sys
out, in_list = [], False
for line in open(sys.argv[1], encoding="utf-8").read().splitlines():
    t = line.strip()
    m = re.match(r"^[-*] (.*)", t)
    if m:
        if not in_list: out.append("<ul>"); in_list = True
        out.append("<li>%s</li>" % html.escape(m.group(1)))
        continue
    if in_list: out.append("</ul>"); in_list = False
    if t: out.append("<p>%s</p>" % re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", html.escape(t)))
if in_list: out.append("</ul>")
print("".join(out))
EOF
)
fi

ITEM="    <item>
      <title>$TITLE</title>
      <pubDate>$DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$SHORT</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINOS</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/$TAG</sparkle:fullReleaseNotesLink>
      <description><![CDATA[$DESC]]></description>
      <enclosure url=\"$URL\" $SIG type=\"application/octet-stream\"/>
    </item>"

if [[ ! -f $FEED ]]; then
  cat > $FEED <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>My Mac Perfection</title>
    <link>https://raw.githubusercontent.com/$REPO/main/$FEED</link>
    <language>en</language>
<!-- items -->
  </channel>
</rss>
EOF
fi
grep -q "<sparkle:version>$BUILD</sparkle:version>" $FEED && { echo "Сборка $BUILD уже есть в $FEED — подними CURRENT_PROJECT_VERSION"; exit 1; }
# Новый релиз — сверху списка.
python3 -I - "$FEED" "$ITEM" <<'EOF'
import sys
p, item = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
s = s.replace("<!-- items -->\n", "<!-- items -->\n" + item + "\n", 1)
open(p, "w", encoding="utf-8").write(s)
EOF
echo "В $FEED добавлена $SHORT ($BUILD): $URL"
