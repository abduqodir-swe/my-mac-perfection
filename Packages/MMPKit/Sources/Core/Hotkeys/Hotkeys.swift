import KeyboardShortcuts

// Глобальные хоткеи «нажал — сработало» идут через KeyboardShortcuts, а не через InputHub.
// Модули объявляют свои имена так же — расширением `KeyboardShortcuts.Name`.

extension KeyboardShortcuts.Name {
    /// Открыть или закрыть главное меню.
    public static let toggleMainMenu = Self("app.toggleMainMenu")
    /// Открыть настройки.
    public static let openSettings = Self("app.openSettings")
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
        HotkeyItem(.toggleMainMenu, "Главное меню"),
        HotkeyItem(.openSettings, "Настройки"),
    ]
}
