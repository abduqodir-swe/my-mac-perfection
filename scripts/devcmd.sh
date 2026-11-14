#!/bin/zsh
# Отправить отладочную команду dev-копии и показать её свежий лог.
#   scripts/devcmd.sh status
#   scripts/devcmd.sh "settings diagnostics"
#   scripts/devcmd.sh log            — только лог за минуту
set -euo pipefail
ID=local.mymacperfection.app.dev
if [[ "${1:-}" != "log" ]]; then
  PID=$(pgrep -x "My Mac Perfection Dev") || { echo "Dev-копия не запущена"; exit 1; }
  echo "$*" > ~/Library/Caches/$ID-cmd.txt
  kill -USR1 $PID
  sleep 0.8
fi
/usr/bin/log show --last ${LOG_LAST:-1m} --info --style compact --predicate "subsystem == \"$ID\"" 2>/dev/null \
  | grep -v "^Timestamp" | tail -${LOG_LINES:-15}
