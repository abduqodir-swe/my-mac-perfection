# My Mac Perfection

One menu-bar app for macOS that replaces a dozen small utilities. Everything lives in one process, with one set of settings and one look, and every part can be switched off.

[Русская версия ниже](#по-русски)

## What's inside

| Module | What it does |
|---|---|
| Island | The notch grows into an "island": media player, file shelf, timer and Pomodoro, calendar with join buttons, widgets in a row, AI-agent status, notification mirror, mascots |
| HUD | Your own volume, brightness, battery and headphones indicator: 8 looks in the island or anywhere on the screen, color by level, glow; charging animations with full-screen effects |
| Clipboard | Searchable history with pins, previews and paste without formatting |
| Mac Fixes | Cut and paste files in Finder with ⌘X, ⌘Q protection, paste images as files, DMG installer, keyboard layout fix, emoji picker, Finder context menu |
| Windows | Snapping to edges, layout shortcuts, layout map at the notch, focus follows mouse, Dock previews, window switcher |
| Screenshots | Area, window and scrolling capture, text and QR recognition, editor, pins, ruler |
| Apps | Cleanup of developer junk and caches, large files and duplicates, uninstaller with leftovers, app and Homebrew updates |
| App Menu | A full-screen app launcher opened by a pinch or a shortcut |
| System | Keep awake, live monitoring, quick toggles (including a microphone kill switch for all apps), busy ports, a screen saver with 13 styles |
| Face Unlock | Opens the Mac from the lock screen when the camera recognizes you; off by default |
| Knocks | Knock once, twice or three times to run a command, using the built-in motion sensor |
| Input | Cleaning mode that locks keyboard and trackpad |

The interface is available in English and Russian. Settings come in six looks, including a native macOS one.

## Privacy & Permissions

My Mac Perfection has **no analytics, no usage tracking, and no account**. Your clipboard history, screenshots, and settings stay on your Mac (`clipboard.sqlite` is stored with `0600` permissions and excluded from Time Machine backups). The only outbound network requests are optional widgets (weather, exchange rates), checking for app updates, and crash reports if you agree to send them.

**Crash reports are voluntary.** Nothing is sent until you say yes: after a crash the app asks, and you can read the report first. In Settings → Diagnostics you can switch to Always or Never at any time.

- What's in a report: Mac model, chip and memory, macOS and app versions, app language, the place of the crash, which modules were running, a short list of events before the crash, and a random install number that only tells repeat crashes apart.
- What isn't: clipboard, screenshots, face data, song or window titles, your name, file paths. The server doesn't store IP addresses.
- Reports go to the developer's own server, are deleted within 90 days, and are never shared with third parties.

**Face Unlock is experimental and off by default.** Recognition runs on your Mac; photos and video are never saved or sent. To open the Mac the app types your password for you, so it keeps the password and the face print in a file encrypted with a key from the Secure Enclave. A regular camera has no depth sensor, so this is less safe than Touch ID: photos are turned away, but a video of you or someone who looks a lot like you may pass. If your Mac holds something important, keep it off.

| Permission | Why it's needed | Optional? |
|---|---|---|
| Accessibility | Global shortcuts, window layouts/snapping, Finder ⌘X cut, ⌘Q protection | Asked on first launch |
| Screen Recording | Area, window, and scrolling screenshots, OCR, ruler | Asked on first launch |
| Full Disk Access | Scanning caches and app leftovers in Apps cleanup | Optional (only if you use cleanup) |
| Calendar & Reminders | Showing upcoming meetings and reminders in the Island | Optional (only if enabled) |
| Camera | Face Unlock: recording your face and recognizing it on the lock screen | Optional (only if enabled) |
| Bluetooth | Quick Bluetooth toggle and turning Bluetooth off on sleep | Optional (only if enabled) |
| System Audio | Live equalizer bars reacting to playing music (nothing is recorded) | Optional (only if enabled) |

## Download

Runs on macOS 15 Sequoia or later, on Apple silicon and Intel Macs.

Get the latest `.dmg` from [Releases](https://github.com/abduqodir-swe/my-mac-perfection/releases), open it and drag the app into Applications.

The current build is a preview and isn't notarized by Apple yet, so macOS blocks the first launch. To open it:

1. Double-click the app and close the warning.
2. Open System Settings → Privacy & Security, scroll down and click **Open Anyway** next to My Mac Perfection.
3. Confirm with your password. After that the app opens normally.

## Building from source

- macOS 27 and Xcode 27 (Swift 6); the app itself runs on macOS 15 and later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

```bash
git clone https://github.com/abduqodir-swe/my-mac-perfection.git
cd my-mac-perfection
echo YOURTEAMID > .team        # optional: your Apple Developer team ID
scripts/build.sh run           # builds the dev copy into build/ and launches it
```

Without a team ID the app is signed ad-hoc. It runs, but macOS asks for permissions again after every rebuild.

`scripts/build.sh release` builds the stable copy, `scripts/build.sh install` puts it into /Applications.

On first launch the island walks you through the permissions: Accessibility (key handling and windows) and Screen Recording (screenshots). Full Disk Access, Calendar, Reminders, Bluetooth and system audio are optional and asked for only when you turn on the feature that needs them.

## Tests

```bash
swift test --package-path Packages/MMPKit
```

## Translations

Russian is the source language. All strings live in `App/Resources/Localizable.xcstrings`; English translations are kept in `scripts/l10n/en/*.json`. The workflow for new strings is in `scripts/l10n/RULES.md` and `scripts/l10n/TRANSLATE.md`. New languages are welcome.

## License

GPL-3.0, see [LICENSE](LICENSE). `Vendor/MediaRemoteAdapter` is under its own BSD-3-Clause license. The face model in `Vendor/SFace` is [SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) from OpenCV Zoo, Apache-2.0.

---

## По-русски

Одно приложение в строке меню вместо десятка мелких утилит для Mac: остров в вырезе экрана, история буфера, доработки Finder, управление окнами, снимки экрана, очистка и обновление приложений, меню приложений, системные тумблеры и мониторинг, вход по лицу, стуки по корпусу. Каждый модуль можно выключить. Интерфейс на русском и английском.

Работает на macOS 15 Sequoia и новее. Скачать: последний `.dmg` на странице [Releases](https://github.com/abduqodir-swe/my-mac-perfection/releases), перетащи приложение в «Программы». Сейчас это предварительная версия без нотаризации Apple, поэтому при первом запуске macOS его заблокирует: дважды щёлкни приложение и закрой предупреждение, затем «Системные настройки → Конфиденциальность и безопасность» → «Всё равно открыть» рядом с My Mac Perfection и подтверди паролем.

**Приватность:** никакой аналитики, слежки и облаков — история буфера, снимки и настройки хранятся только локально (база буфера закрыта правами `0600` и исключена из Time Machine). В сеть приложение ходит только за погодой, курсами валют, проверкой обновлений и, если ты согласишься, с отчётом о падении. Доступ к диску, Календарю, камере, Bluetooth и системному звуку запрашивается только при включении соответствующих функций.

**Отчёты о падениях добровольные.** Без твоего согласия ничего не уходит: после падения программа спросит, а отчёт можно сначала прочитать. В «Настройки → Диагностика» выбирается «Всегда», «Спрашивать» или «Никогда». В отчёте: модель Mac, процессор и память, версии macOS и программы, язык, место падения, работавшие модули, короткий список событий перед падением и случайный номер установки, чтобы отличать повторы. Буфера, снимков, данных лица, названий песен и окон, имени и путей к файлам там нет, IP-адреса сервер не хранит. Отчёты лежат на сервере разработчика, удаляются в течение 90 дней и не передаются третьим лицам.

**Face Unlock — экспериментальная функция, по умолчанию выключена.** Лицо распознаётся на самом Mac, фото и видео не сохраняются и никуда не отправляются. Чтобы открыть Mac, программа вводит твой пароль, поэтому хранит его вместе с отпечатком лица в файле, зашифрованном ключом из Secure Enclave. У обычной камеры нет датчика глубины, поэтому это слабее Touch ID: фотографию программа отклоняет, но видео с тобой или очень похожий человек могут пройти. Если на Mac что-то важное, не включай.

Сборка из исходников: нужны macOS 27, Xcode 27 и XcodeGen (`brew install xcodegen`), затем `scripts/build.sh run`. ID команды разработчика можно положить в файл `.team`.

Лицензия GPL-3.0.
