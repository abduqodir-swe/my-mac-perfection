#!/bin/zsh
# Проверка готового приложения: нет ли классов, которые освобождаются через swift_task_deinitOnExecutor.
# В системах до macOS 26.4 эта функция Swift роняет приложение (swiftlang/swift#88036), а компилятор
# вставляет её в каждый класс главного потока без явного deinit. Лекарство — строка в классе:
#     nonisolated deinit {}
#   scripts/check-deinit.sh "build/release/My Mac Perfection.app"
set -euo pipefail
APP=${1:?Укажи путь к .app}
BAD=0
while IFS= read -r f; do
  file -b "$f" | grep -q Mach-O || continue
  ARCH=$(lipo -archs "$f" | tr ' ' '\n' | grep -m1 -E '^arm64$' || lipo -archs "$f" | awk '{print $1}')
  # ResourceBundleClass создаёт сам Xcode, объектов у него не бывает.
  LIST=$(otool -arch "$ARCH" -tV "$f" \
    | awk '/^[^ \t0-9].*:$/{f=$0} /deinitOnExecutor/ && f ~ /fD:$/{print f}' | sort -u \
    | xcrun swift-demangle | sed 's/\.__deallocating_deinit:$//' | grep -v ResourceBundleClass || true)
  if [[ -n "$LIST" ]]; then
    echo "Упадёт на macOS 15 — добавь «nonisolated deinit {}» ($(basename "$f")):"
    echo "$LIST" | sed 's/^/  /'
    BAD=1
  fi
done < <(find "$APP/Contents" -type f \( -perm +111 -o -name "*.dylib" \) -not -path "*/Sparkle.framework/*")
(( BAD == 0 )) && echo "Освобождение объектов: безопасно для macOS 15"
exit $BAD
