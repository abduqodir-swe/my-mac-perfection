# Translation pass (RU → EN)

Your list: `scripts/l10n/todo/<name>.txt`. Each line: the catalog key as a JSON string, optional
`// comment: …`, and `@ file:line` where it is used. Open the file at that line when the meaning is unclear.

Write `scripts/l10n/en/<name>.json` — one JSON object: `{ "<key exactly as listed>": "English", … }`.
- Copy the key byte-for-byte (JSON-escaped as in the list). A key that doesn't match is silently ignored.
- Keep every format specifier (`%@`, `%lld`, `%lf`, `%%`…) — same count, same types. If English needs a
  different order, use positional ones: `%2$@ … %1$lld`.
- Keys with `comment: plural` get an object instead of a string:
  `{"en": {"one": "%lld file", "other": "%lld files"},
    "ru": {"one": "%lld файл", "few": "%lld файла", "many": "%lld файлов", "other": "%lld файла"}}`
  (the `ru` forms are the correct Russian forms built from the key; the key itself usually holds the "many" form).
- Validate: `python3 -c "import json;json.load(open('scripts/l10n/en/<name>.json'))"`.
- Do not edit the catalog or Swift files in this pass (except a real bug you find — report it instead).

## Style
- Native macOS English, short and plain, like Apple's own apps. Title Case for buttons, menu items, window and
  page titles, tab names; sentence case for row titles, subtitles, descriptions, toasts and hints.
- Keep the friendly informal tone of the Russian (it addresses the user as «ты»), but no slang.
- Use Apple's own English names for macOS things: System Settings, Accessibility, Screen Recording,
  Full Disk Access, Login Items, Desktop & Dock, Control Center, Notification Center, Do Not Disturb,
  Mission Control, Spotlight, Finder, Dock, menu bar, Trash, Downloads, Launchpad, Stage Manager.
- Symbols like ⌘ ⌥ ⇧ ⌃ ·, «» → use “ ” in English, ×, →, emoji: keep.
- Units: «мин» → min, «с» → s, «ч» → h, «ГБ» → GB, «МБ» → MB.
- All-caps Russian keys → all-caps English.

## Glossary (use consistently)
Module names: Остров → Island · Буфер → Clipboard · Доработки Mac → Mac Fixes · Окна → Windows ·
Снимки → Screenshots · Приложения → Apps · Ввод → Input · Система → System · Меню приложений → App Menu.
Mascots: Бульк → Plop · Блик → Glint · Миг → Blink · Клякса → Blot.
Полка → Shelf · Плеер → Player · Таймер → Timer · Календарь → Calendar · Виджеты → Widgets · крылья → wings ·
челка/вырез → notch · хоткей/сочетание → shortcut · Режим чистки → Cleaning Mode · Не спать → Keep Awake ·
Безопасный режим → Safe Mode · Знакомство → Welcome Tour · Обзор → Overview · Разрешения → Permissions ·
Диагностика → Diagnostics · Перенос настроек → Transfer Settings · Оформление → Appearance ·
Перехват (клавиш) → key interception · Заставка → Screen Saver · Стук/стуки → knock/knocks ·
Карточка снимка → screenshot card · Линейка → Ruler · Закреп (pin) → Pin.
