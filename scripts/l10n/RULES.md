# Localization rules (RU + EN)

The app's UI is written in Russian. We are adding full English. Source language = Russian; the catalog key
IS the Russian text. All strings (app + every MMPKit module) live in ONE catalog in the app bundle:
`App/Resources/Localizable.xcstrings`. It is filled automatically: the compiler extracts every localizable
literal during the build, `scripts/l10n/sync.sh` merges them in, `scripts/l10n/apply.py` merges English
translations from `scripts/l10n/en/*.json`. Runtime lookups go to `Bundle.main`, which is the default for
`Text("…")` and `String(localized:)` — never pass `bundle: .module`.

Language is chosen in Settings (`AppLanguage` in Core) and the app restarts, so a string resolved once at
launch (static lets, descriptors) is fine.

## What is localized automatically (leave as is)
SwiftUI initializers that take a `LocalizedStringKey` literal: `Text("…")`, `Button("…")`, `Toggle("…")`,
`Label("…", systemImage:)`, `Section("…")`, `Picker("…")`, `Menu("…")`, `.help("…")`, `.navigationTitle("…")`,
`.accessibilityLabel("…")`, `TextField("…")`, `Text("Найдено \(n)")` (interpolation becomes `%lld`/`%@`).

## What you must wrap with `String(localized: "…")`
Every OTHER user-visible Russian literal, i.e. anything typed `String`:
- arguments of our own components: `Row("…", subtitle: "…")`, `SectionLabel("…")`, `PageTitle("…")`,
  `FixSection(title:)`, `WindowSection(title:)`, `toggleRow(…)`, `IconTile`, `Card` captions, etc.
  Wrap at the call site; do NOT change the signatures of shared Core components.
- module descriptors (`name:`, `summary:`, quick action titles), enum `title`/`subtitle`/`label` properties,
  `return "…"`, `case .x: "…"`, arrays/dictionaries of display strings (wrap each element),
  toasts (`Toasts.show("…")`), island banners/wings texts, `NSMenuItem(title:)`, `addItem(withTitle:)`,
  `NSAlert` texts, `toolTip`, `ModuleError("…")` and other errors shown to the user, `.limited("…")` status
  reasons, accessibility strings, progress/phase texts shown in UI, notification texts.
- `Text(cond ? "а" : "б")`, `Text("…" + x)` and any `Text(stringVariable)` source: make the String localized
  where it is produced.
- `String(format: "%d файлов", n)` → `String(localized: "\(n) файлов")`.
- `scripts/l10n/wrap.py FILE LINE [LINE…]` wraps every Cyrillic literal on the given lines and prints lines it
  could not handle (nested quotes inside `\( )`). Check its output; it is a helper, not a substitute for reading.

## Whole sentences, plurals
- Keep the interpolation inside one localized sentence: `String(localized: "Удалено \(n) файлов из \(folder)")`.
  Never glue a sentence from separately translated fragments (English word order differs).
- Counted nouns: replace `ModuleRegistry.plural(n, "файл", "файла", "файлов")`-style code with one string
  `String(localized: "\(n) файлов", comment: "plural")` (or `Text("\(n) файлов")` is NOT enough — use the
  String form with `comment: "plural"` so the translation pass knows to add plural forms). Keep the helper itself.
- Dates/weekdays/months: replace `Locale(identifier: "ru_RU")` used for DISPLAY with `AppLocale.current`
  (Core). Hand-written Russian month/weekday arrays → formatter with `AppLocale.current`, or localize each.

## Do NOT touch
- Logs (`log.info/notice/error…`, `Logger`, `print`), debug commands (`DebugCommands.swift`, `#if DEBUG` code),
  comments (stay Russian), UserDefaults keys, ids, file formats.
- `rawValue`s of enums that are persisted — add/keep a separate localized `title` instead.
- Strings compared with system/other-app data (AX titles like "Закрыть"/"Close", menu titles of other apps,
  AppleScript, bundle ids, app names) — they must stay exactly as they are.
- Wording: don't rephrase Russian text (the key must stay the same as what the user knows). Exception: module
  "Mac Fixes" is now «Доработки Mac» in Russian (English: "Mac Fixes").

## Process
- Do NOT build (`xcodebuild`, `swift build`, `scripts/build.sh`) — the lead builds everything at once.
  Do NOT commit. Edit only your assigned files. Be careful with syntax: one wrong paren breaks everyone.
- When done, report: files changed, anything you could not localize (text baked into images, Russian-only
  logic like grammatical cases), and any non-obvious change (e.g. new `title` property, locale changes).
