import KeyboardShortcuts

// Глобальные хоткеи «нажал — сработало» идут через KeyboardShortcuts, а не через InputHub.
// Модули объявляют свои имена так же — расширением `KeyboardShortcuts.Name`.

extension KeyboardShortcuts.Name {
    /// Открыть или закрыть главное меню.
    public static let toggleMainMenu = Self("app.toggleMainMenu")
    /// Открыть настройки.
    public static let openSettings = Self("app.openSettings")
    /// Показать шпаргалку активных хоткеев.
    public static let showHotkeys = Self("app.showHotkeys")
}

/// Описание хоткея для экрана «Хоткеи».
public struct HotkeyItem: Identifiable {
    public let name: KeyboardShortcuts.Name
    public let title: String
    public var id: String { name.rawValue }

    public init(_ name: KeyboardShortcuts.Name, _ title: String) {
        self.name = name; self.title = title
    }
}

public enum Hotkeys {
    /// Хоткеи приложения. Модули добавят свои в следующих фазах.
    public static let app: [HotkeyItem] = [
        HotkeyItem(.toggleMainMenu, String(localized: "Главное меню")),
        HotkeyItem(.openSettings, String(localized: "Настройки")),
        HotkeyItem(.showHotkeys, String(localized: "Шпаргалка хоткеев")),
    ]

    // MARK: Кто держит сочетание

    // Зарегистрированное сочетание без работающего модуля глотает нажатие во всех приложениях,
    // поэтому модуль держит свои сочетания только пока работает: enable при запуске, disable при остановке.

    /// Имена работающих модулей. Ключ — rawValue: в равенство `Name` входит и сочетание по умолчанию.
    private static var live: [String: KeyboardShortcuts.Name] = [:]

    /// Модуль запущен: его сочетания регистрируются (после разовой подписки onKeyDown/onKeyUp).
    public static func enable(_ names: [KeyboardShortcuts.Name]) {
        for n in names { live[n.rawValue] = n }
        KeyboardShortcuts.enable(names)
    }

    /// Модуль остановлен: его сочетания отпускаются.
    public static func disable(_ names: [KeyboardShortcuts.Name]) {
        for n in names { live[n.rawValue] = nil }
        release(names)
    }

    /// Должно ли сочетание сейчас держаться: модуль работает или это хоткей приложения (держится всегда).
    public static func isLive(_ name: KeyboardShortcuts.Name) -> Bool {
        live[name.rawValue] != nil || app.contains { $0.name.rawValue == name.rawValue }
    }

    /// Отпустить сочетания неработающих имён. Recorder и setShortcut регистрируют новое сочетание всегда —
    /// звать после записи сочетания.
    public static func settle(_ names: [KeyboardShortcuts.Name]) {
        release(names.filter { !isLive($0) })
    }

    /// Отпустить сочетания имён, кроме тех, что стоят и на работающем имени (регистрация общая на сочетание).
    private static func release(_ names: [KeyboardShortcuts.Name]) {
        let held = Set((Array(live.values) + app.map(\.name)).compactMap { KeyboardShortcuts.getShortcut(for: $0) })
        KeyboardShortcuts.disable(names.filter { n in
            KeyboardShortcuts.getShortcut(for: n).map { !held.contains($0) } ?? false
        })
    }
}
