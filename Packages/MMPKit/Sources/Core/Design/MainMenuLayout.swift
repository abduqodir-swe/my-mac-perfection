import SwiftUI

/// Вид главного меню: выбирается в настройках («Обзор» → «Главное меню»).
public enum MainMenuLayout: String, CaseIterable, Identifiable, Sendable {
    /// Всё на одном экране: действия плитками, тумблеры, показатели одной строкой.
    case console
    /// Две вкладки: «Действия» и «Система» — меню короче.
    case tabs

    public static let key = "mainMenu.layout"
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .console: String(localized: "Пульт")
        case .tabs: String(localized: "Две вкладки")
        }
    }

    public static var current: MainMenuLayout {
        MainMenuLayout(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .console
    }
}

extension EnvironmentValues {
    /// Вид главного меню: карточки модулей подстраивают под него свою раскладку.
    @Entry public var mainMenuLayout: MainMenuLayout = .console
}
