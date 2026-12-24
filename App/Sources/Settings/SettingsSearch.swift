import Core
import SwiftUI

/// Строка индекса поиска по настройкам: фича, раздел, ключевые слова на RU/EN и целевая страница.
struct SearchEntry: Identifiable {
    let id: String
    let title: String
    let section: String
    let page: SettingsPage
    let symbol: String
    let color: Color?
    let keywords: String
}

enum SettingsSearch {
    /// Подобрать подходящие пункты настроек по запросу (регистронезависимо, по всем словам).
    static func match(_ query: String, registry: ModuleRegistry) -> [SearchEntry] {
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !terms.isEmpty else { return [] }
        return entries(registry: registry).filter { e in
            let hay = "\(e.title) \(e.section) \(e.keywords)".lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    private static func entries(registry: ModuleRegistry) -> [SearchEntry] {
        var list: [SearchEntry] = [
            // Общие страницы
            SearchEntry(id: "ov.theme", title: String(localized: "Оформление"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "paintbrush", color: nil,
                        keywords: "тема вид светлая тёмная стекло системная theme appearance dark light glass native"),
            SearchEntry(id: "ov.autostart", title: String(localized: "Открывать при входе в систему"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "power", color: nil,
                        keywords: "автозапуск старт вход login item autostart launch"),
            SearchEntry(id: "ov.lang", title: String(localized: "Язык"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "globe", color: nil,
                        keywords: "русский английский перевод language english russian locale"),
            SearchEntry(id: "ov.motion", title: String(localized: "Анимации"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "sparkles", color: nil,
                        keywords: "движение пружины спокойно reduce motion animations"),
            SearchEntry(id: "ov.updates", title: String(localized: "Обновления"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "arrow.down.circle", color: nil,
                        keywords: "версия проверить sparkle update check version"),
            SearchEntry(id: "ov.tour", title: String(localized: "Знакомство"), section: String(localized: "Обзор"),
                        page: .overview, symbol: "hand.wave", color: nil,
                        keywords: "онбординг первый запуск welcome tour onboarding"),
            SearchEntry(id: "perm.all", title: String(localized: "Разрешения"), section: String(localized: "Разрешения"),
                        page: .permissions, symbol: "lock.shield", color: nil,
                        keywords: "универсальный доступ запись экрана полный диск буфер accessibility screen recording full disk tcc privacy"),
            SearchEntry(id: "hk.all", title: String(localized: "Хоткеи"), section: String(localized: "Хоткеи"),
                        page: .hotkeys, symbol: "command", color: nil,
                        keywords: "сочетания клавиш горячие клавиши конфликты аварийная shortcuts hotkeys panic"),
            SearchEntry(id: "tr.all", title: String(localized: "Перенос настроек"), section: String(localized: "Перенос настроек"),
                        page: .transfer, symbol: "arrow.left.arrow.right", color: nil,
                        keywords: "экспорт импорт автобэкап json резервная копия backup export import"),
            SearchEntry(id: "diag.all", title: String(localized: "Диагностика"), section: String(localized: "Диагностика"),
                        page: .diagnostics, symbol: "stethoscope", color: nil,
                        keywords: "логи ошибки отчёт безопасный режим удалить приложение logs report safe mode uninstall"),
        ]

        // Сами модули
        for m in registry.modules where !m.descriptor.id.hasPrefix("test.") {
            let d = m.descriptor
            list.append(SearchEntry(id: "mod.\(d.id)", title: d.name, section: String(localized: "Модули"),
                                    page: .module(d.id), symbol: d.symbol, color: d.color.color, keywords: d.summary))
        }

        // Ключевые возможности по модулям
        func add(_ id: String, _ title: String, _ modID: String, _ keywords: String) {
            guard let d = registry.module(modID)?.descriptor else { return }
            list.append(SearchEntry(id: id, title: title, section: d.name, page: .module(modID),
                                    symbol: d.symbol, color: d.color.color, keywords: keywords))
        }

        // Остров
        add("n.player", String(localized: "Плеер и эквалайзер"), "notch", "музыка треки обложка player music equalizer audio")
        add("n.shelf", String(localized: "Полка файлов и загрузки"), "notch", "перетаскивание downloads shelf drop files")
        add("n.timer", String(localized: "Таймер и Помодоро"), "notch", "таймер pomodoro timer focus break")
        add("n.cal", String(localized: "Календарь и встречи"), "notch", "напоминания zoom meet calendar events reminders")
        add("n.widgets", String(localized: "Виджеты: погода, валюты, часы, заметка"), "notch", "погода курс валют город weather rates clocks note")
        add("n.mascot", String(localized: "Маскоты"), "notch", "бульк блик миг клякса mascot plop glint blink blot")
        add("n.agents", String(localized: "AI-агенты"), "notch", "claude code codex хуки hooks agent")
        add("n.notes", String(localized: "Уведомления в острове"), "notch", "баннеры уведомления notification mirror banners")

        // HUD
        add("h.look", String(localized: "Вид HUD: цифра, капсула, кольцо, полоска"), "hud", "тост место на экране цвет свечение анимация гибридный hud style toast ring capsule glow color")
        add("h.charge", String(localized: "Анимации зарядки"), "hud", "батарея заряд свечение экрана искры волна жидкость пилюля battery charging animation glow sparks liquid low")
        add("h.what", String(localized: "Громкость, яркость и зарядка"), "hud", "наушники hud volume brightness battery airpods bluetooth")

        // Face Unlock
        add("f.look", String(localized: "Записать лицо"), "faceunlock", "камера распознавание узнавание облик очки face id camera recognition enroll look")
        add("f.test", String(localized: "Проверить узнавание"), "faceunlock", "лицо тест камера сходство face test match")

        // Буфер
        add("c.hist", String(localized: "История буфера и лимит"), "clipboard", "копирование вставка без форматирования закрепы history paste plain pins")
        add("c.excl", String(localized: "Исключения буфера и ссылки"), "clipboard", "пароли приватность utm очистка ссылок ignored apps passwords clean links")

        // Доработки Mac
        add("m.finder", String(localized: "Вырезать ⌘X и вставка картинок в Finder"), "macfixes", "finder cut paste image delete backspace контекстное меню")
        add("m.quit", String(localized: "Защита от случайного ⌘Q и ⌘W"), "macfixes", "выход закрытие удержание двойное нажатие quit guard")
        add("m.dmg", String(localized: "Установщик DMG"), "macfixes", "образы установка перенос dmg installer")
        add("m.layout", String(localized: "Исправить раскладку и смена языка"), "macfixes", "двойной shift перепечатать раскладка по приложениям мгновенная layout fix instant switch")
        add("m.emoji", String(localized: "Выбор эмодзи"), "macfixes", "смайлы emoji picker")
        add("m.music", String(localized: "Блокировка Apple Music"), "macfixes", "наушники play pause music block")

        // Окна
        add("w.snap", String(localized: "Прилипание окон и анимации"), "windows", "края магнит неон раскладки snapping magnet neon tiling")
        add("w.map", String(localized: "Карта раскладок у выреза"), "windows", "зоны перетаскивание layout map zones")
        add("w.switch", String(localized: "Переключатель окон и ⌘Tab"), "windows", "окна cmd tab window switcher carousel")
        add("w.dock", String(localized: "Превью и клик по значку в Dock"), "windows", "dock preview click minimize hide")
        add("w.fixes", String(localized: "Зелёная кнопка, выход по окну, фокус"), "windows", "zoom fullscreen quit last window focus follows mouse")

        // Снимки
        add("s.cap", String(localized: "Снимки области, окна и прокрутки"), "capture", "скриншот длинный редактор screenshot scroll editor")
        add("s.folder", String(localized: "Куда сохранять снимки"), "capture", "папка место скриншоты сохранение screenshot save folder location")
        add("s.ocr", String(localized: "Распознавание текста, QR, закреп, линейка"), "capture", "ocr qr pin ruler измерение пиксели")

        // Приложения
        add("a.clean", String(localized: "Очистка кешей, больших файлов и дубликатов"), "cleaner", "мусор xcode deriveddata симуляторы cache duplicates large files simulators")
        add("a.uninst", String(localized: "Удаление приложений, хвосты и обновления"), "cleaner", "деинсталлятор homebrew brew updates leftovers uninstall")

        // Меню приложений
        add("l.menu", String(localized: "Меню приложений и жест щипка"), "launcher", "лаунчер папки трекпад app menu pinch folders")

        // Система
        add("sys.awake", String(localized: "Не спать и мониторинг системы"), "system", "кофеин сон cpu ram сеть keep awake monitor")
        add("sys.toggles", String(localized: "Быстрые тумблеры, микрофон и порты"), "system", "тёмная night shift bluetooth wifi скрытые dock mic ports")
        add("sys.saver", String(localized: "Заставка экрана"), "system", "часы стили screen saver clock")

        // Док
        add("d.dock", String(localized: "Свой Dock вместо системного"), "dock", "док панель значки увеличение автоскрытие корзина dock magnification autohide trash")
        add("d.folders", String(localized: "Проводник в Доке"), "dock", "папки места explorer places загрузки папка стопка добавить folder downloads stack")

        // Ввод
        add("i.knock", String(localized: "Команды по стуку"), "knock", "стуки по корпусу столу акселерометр датчик движения вибрация knock accelerometer tap vibration")
        add("i.clean", String(localized: "Режим чистки клавиатуры и трекпада"), "input", "блокировка протереть cleaning mode lock keyboard")

        return list
    }
}
