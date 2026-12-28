import AppKit
import SwiftUI

/// Вид всплывающих окон: свой тёмный «Остров» или системный, как меню macOS.
public enum PanelStyle: String, CaseIterable, Identifiable, Sendable {
    case island, system

    public static let key = "app.panelStyle"
    public static var current: PanelStyle { PanelStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .island }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .island: String(localized: "Остров")
        case .system: String(localized: "Системный")
        }
    }

    public var themeStyle: ThemeStyle { self == .system ? .native : .island }

    /// Светлое или тёмное окно: «Остров» всегда тёмный, системный — по выбранному цвету.
    public static var appearance: NSAppearance? {
        guard current == .system else { return NSAppearance(named: .darkAqua) }
        let dark = switch PanelTone.current {
        case .auto: AppTheme.systemIsDark
        case .light: false
        case .dark: true
        }
        return NSAppearance(named: dark ? .darkAqua : .aqua)
    }
}

/// Цвет системного вида.
public enum PanelTone: String, CaseIterable, Identifiable, Sendable {
    case auto, light, dark

    public static let key = "app.panelTone"
    public static var current: PanelTone { PanelTone(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .auto }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: String(localized: "Как в macOS")
        case .light: String(localized: "Светлый")
        case .dark: String(localized: "Тёмный")
        }
    }
}

/// Светлая ли сейчас macOS — чтобы уже созданные окна перерисовались, когда тему сменили.
@Observable final class SystemAppearance {
    nonisolated deinit {}
    static let shared = SystemAppearance()
    private(set) var isDark = AppTheme.systemIsDark

    private init() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemAppearance.shared.isDark = AppTheme.systemIsDark }
        }
    }
}

private struct PanelLook: ViewModifier {
    @AppStorage(PanelStyle.key) private var styleRaw = PanelStyle.island.rawValue
    @AppStorage(PanelTone.key) private var toneRaw = PanelTone.auto.rawValue

    func body(content: Content) -> some View {
        let style = PanelStyle(rawValue: styleRaw) ?? .island
        let dark = switch PanelTone(rawValue: toneRaw) ?? .auto {
        case .auto: SystemAppearance.shared.isDark
        case .light: false
        case .dark: true
        }
        content
            .environment(\.themeStyle, style.themeStyle)
            .environment(\.colorScheme, style == .system && !dark ? .light : .dark)
    }
}

extension ThemeStyle {
    /// Цвет выбора: в системном виде — акцент macOS, в «Острове» — наш.
    public var accent: Color { self == .native ? Color(nsColor: .controlAccentColor) : Palette.accent }
}

extension View {
    /// Всплывающее окно (не `FloatingPanelController`): светлое или тёмное и вид по настройке.
    /// Самому окну при показе ставят `PanelStyle.appearance`.
    public func panelLook() -> some View { modifier(PanelLook()) }

    /// Фон системного вида: материал меню и тонкая обводка.
    public func systemSurface(radius: CGFloat) -> some View { modifier(SystemSurface(radius: radius)) }
}

private struct SystemSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if reduceTransparency { shape.fill(Color(nsColor: .windowBackgroundColor)) }
                else { VisualEffect(material: .menu).clipShape(shape) }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }
}
