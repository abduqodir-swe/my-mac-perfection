#!/bin/zsh
# Собрать строки из кода в каталоги: после сборки (scripts/build.sh) компилятор кладёт .stringsdata
# для каждого файла; здесь они сливаются в каталоги бандлов. Пакетный код читает каталог приложения.
#   App/Resources/Localizable.xcstrings      ← App + все модули MMPKit
#   FinderMenu/Localizable.xcstrings         ← расширение Finder
set -euo pipefail
cd "$(dirname "$0")/../.."
DD=build/DerivedData/Build/Intermediates.noindex
CONFIG=${1:-Debug}
app=( ${(f)"$(find $DD/MMPKit.build/$CONFIG $DD/MyMacPerfection.build/$CONFIG/MyMacPerfection.build -name '*.stringsdata' \
  ! -path '*GRDB*' ! -path '*KeyboardShortcuts*' ! -path '*TestModules*' ! -name 'ExtractedAppShortcutsMetadata.stringsdata')"} )
args=(); for f in $app; do args+=(--stringsdata $f); done
xcrun xcstringstool sync App/Resources/Localizable.xcstrings $args
if [[ -f FinderMenu/Localizable.xcstrings ]]; then
  fm=( ${(f)"$(find $DD/MyMacPerfection.build/$CONFIG/FinderMenu.build -name '*.stringsdata' ! -name 'ExtractedAppShortcutsMetadata.stringsdata')"} )
  args=(); for f in $fm; do args+=(--stringsdata $f); done
  xcrun xcstringstool sync FinderMenu/Localizable.xcstrings $args
fi
python3 -c "import json;d=json.load(open('App/Resources/Localizable.xcstrings'));s=d['strings'];print('keys',len(s),'with en',sum(1 for v in s.values() if 'en' in v.get('localizations',{})))"
