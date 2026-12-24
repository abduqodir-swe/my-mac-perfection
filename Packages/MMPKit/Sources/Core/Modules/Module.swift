import KeyboardShortcuts
import SwiftUI
import os

/// Описание модуля: всё, что нужно реестру и интерфейсу без запуска модуля.
public struct ModuleDescriptor: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let symbol: String
    public let color: ModuleColor
    public let permissions: [Permission]
    public let enabledByDefault: Bool

    public init(id: String, name: String, summary: String, symbol: String, color: ModuleColor,
                permissions: [Permission] = [], enabledByDefault: Bool = true) {
        self.id = id; self.name = name; self.summary = summary; self.symbol = symbol
        self.color = color; self.permissions = permissions; self.enabledByDefault = enabledByDefault
    }
}

/// Что модуль сообщает после запуска.
public enum ModuleActivation: Sendable {
    case running
    case limited(String)
}

/// Как устранить проблему модуля.
public enum ModuleFix: Equatable, Sendable {
    case grant(Permission)
    case retry
}

/// Состояние модуля для интерфейса и диагностики.
public enum ModuleStatus: Equatable, Sendable {
    case off
    case starting
    case running
    case limited(String, fix: ModuleFix?)
    case stopped(String, fix: ModuleFix?)

    public var title: String {
        switch self {
        case .off: String(localized: "Выключен")
        case .starting: String(localized: "Запускается")
        case .running: String(localized: "Работает")
        case .limited: String(localized: "Ограничен")
        case .stopped: String(localized: "Не запущен")
        }
    }

    public var reason: String? {
        switch self {
        case .limited(let r, _), .stopped(let r, _): r
        default: nil
        }
    }

    public var fix: ModuleFix? {
        switch self {
        case .limited(_, let f), .stopped(_, let f): f
        default: nil
        }
    }

    public var dotColor: Color {
        switch self {
        case .running: Palette.success
        case .limited, .starting: Palette.warning
        case .stopped: Palette.danger
        case .off: Palette.textSecondary
        }
    }
}

/// Сервисы Core, доступные модулю. Модули не знают друг о друге — только о Core.
public struct ModuleContext {
    public let input: InputHub
    public let permissions: PermissionCenter
    public let toasts: Toasts
    public let defaults: ModuleDefaults
    public let log: Logger
}

/// Настройки модуля в UserDefaults с префиксом `module.<id>.` — попадают в экспорт и бэкап.
public struct ModuleDefaults {
    let prefix: String
    public init(moduleID: String) { prefix = "module.\(moduleID)." }

    public func key(_ name: String) -> String { prefix + name }
    public func bool(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: key(name)) }
    public func set(_ value: Any?, for name: String) { UserDefaults.standard.set(value, forKey: key(name)) }
    public func value(_ name: String) -> Any? { UserDefaults.standard.object(forKey: key(name)) }
}

/// Контракт модуля. Выключенный модуль ничего не держит: ни таймеров, ни наблюдателей, ни перехватов.
public protocol Module: AnyObject {
    var descriptor: ModuleDescriptor { get }
    /// Запустить модуль. Ошибка → «Не запущен» с текстом ошибки.
    func activate(_ context: ModuleContext) async throws -> ModuleActivation
    /// Освободить всё, что модуль держит.
    func deactivate()
    /// Экран настроек модуля.
    func settingsView() -> AnyView
    /// Плитки быстрых действий для главного меню (пока модуль работает).
    var quickActions: [QuickAction] { get }
    /// Глобальные хоткеи модуля — для экрана «Хоткеи».
    var hotkeys: [HotkeyItem] { get }
    /// Карточка модуля в главном меню (пока модуль работает): мониторинг, «Не спать».
    var menuCard: AnyView? { get }
}

extension Module {
    public var quickActions: [QuickAction] { [] }
    public var hotkeys: [HotkeyItem] { [] }
    public var menuCard: AnyView? { nil }
}

/// Плитка быстрого действия в главном меню.
public struct QuickAction: Identifiable {
    public let id: String
    public let title: String
    public let symbol: String
    public let color: ModuleColor
    /// Сочетание этого действия — подписывается рядом с ним в главном меню.
    public let hotkey: KeyboardShortcuts.Name?
    /// Варианты действия: плитка открывает их списком вместо того, чтобы сразу запустить `run`.
    public let options: [QuickAction]
    public let run: () -> Void

    public init(id: String, title: String, symbol: String, color: ModuleColor, hotkey: KeyboardShortcuts.Name? = nil,
                options: [QuickAction] = [], run: @escaping () -> Void) {
        self.id = id; self.title = title; self.symbol = symbol; self.color = color
        self.hotkey = hotkey; self.options = options; self.run = run
    }

    /// Текущее сочетание строкой («⇧⌘4») или nil, если не задано.
    public var hotkeyText: String? { hotkey.flatMap { KeyboardShortcuts.getShortcut(for: $0)?.description } }
}

public struct ModuleError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension Notification.Name {
    /// Картинку (PNG в `object`) убрать из истории буфера: снимок закрыли крестиком.
    public static let mmpForgetImage = Notification.Name("mmp.forgetImage")
}
