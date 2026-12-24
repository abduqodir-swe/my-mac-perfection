import AppKit
import SwiftUI

// Токены направления «Остров» (DESIGN.md). Стартовые значения, подгоняются по ходу.

/// Каждый цвет знает светлый и тёмный вариант: светлый виден только в окне настроек и главном меню
/// при светлой теме, всё остальное (остров, панели) принудительно тёмное.
public enum Palette {
    public static let island = Color.black
    public static let panel = Color(light: Color(hex: 0xF6F6F8).opacity(0.82), dark: Color(hex: 0x101014).opacity(0.80))
    public static let panelSolid = Color(light: Color(hex: 0xF4F4F6), dark: Color(hex: 0x121216))
    public static let panelBorder = Color(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.09))
    public static let fill = Color(light: Color.black.opacity(0.045), dark: Color.white.opacity(0.07))
    public static let fillStrong = Color(light: Color.black.opacity(0.085), dark: Color.white.opacity(0.13))
    /// Фон карточки: в тёмной — лёгкая заливка, в светлой — белая карточка на сером окне.
    public static let card = Color(light: Color.white, dark: Color.white.opacity(0.07))
    /// Фон окна настроек и боковой панели.
    public static let window = Color(light: Color(hex: 0xEEEEF1), dark: Color(hex: 0x141417))
    public static let sidebar = Color(light: Color.black.opacity(0.035), dark: Color.black.opacity(0.25))
    public static let textPrimary = Color(light: Color(hex: 0x1D1D1F), dark: Color(hex: 0xF5F5F7))
    public static let textSecondary = Color(light: Color.black.opacity(0.55), dark: Color.white.opacity(0.58))
    public static let accent = Color(light: Color(hex: 0xF0A000), dark: Color(hex: 0xFFB020))
    public static let onAccent = Color(hex: 0x231600)
    public static let selection = Color(light: Color(hex: 0xF0A000).opacity(0.2), dark: Color(hex: 0xFFB020).opacity(0.17))
    public static let selectionText = Color(light: Color(hex: 0x9A5A00), dark: Color(hex: 0xFFD27A))
    public static let success = Color(light: Color(hex: 0x1E9E50), dark: Color(hex: 0x4ADE80))
    public static let danger = Color(light: Color(hex: 0xE0352B), dark: Color(hex: 0xFF453A))
    public static let warning = Color(light: Color(hex: 0xC98100), dark: Color(hex: 0xFFB020))
}

/// Цвет модуля. Используется только в плитке значка, тумблере и заголовке модуля.
public enum ModuleColor: String, CaseIterable, Sendable {
    case clipboard, finder, notch, windows, capture, cleaner, input, launcher, system, dock, hud, face

    public var color: Color { Color(light: Self.darker(base), dark: base) }

    /// Исходный цвет модуля (тёмная тема).
    public var base: Color {
        switch self {
        case .clipboard: Color(hex: 0xFFB020)
        case .finder: Color(hex: 0x4C9DFF)
        case .notch: Color(hex: 0xFF6FA3)
        case .windows: Color(hex: 0xB4E04B)
        case .capture: Color(hex: 0xFF5A4F)
        case .cleaner: Color(hex: 0x4ADE80)
        case .input: Color(hex: 0xFF8A3D)
        case .launcher: Color(hex: 0xA78BFA)
        case .system: Color(hex: 0x94A3B8)
        case .dock: Color(hex: 0x38BDF8)
        case .hud: Color(hex: 0x2DD4BF)
        case .face: Color(hex: 0xE879F9)
        }
    }

    /// На белом яркие цвета (салатовый, мятный) не читаются — в светлой теме они темнее.
    private static func darker(_ c: Color) -> Color {
        Color(nsColor: NSColor(c).blended(withFraction: 0.28, of: .black) ?? NSColor(c))
    }
}

public enum Radius {
    public static let islandExpanded: CGFloat = 32
    public static let islandWings: CGFloat = 18
    public static let panel: CGFloat = 20
    public static let card: CGFloat = 14
    public static let row: CGFloat = 12
    public static let button: CGFloat = 11
    public static let tile: CGFloat = 9
}

public enum Spacing {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 20
    public static let xxl: CGFloat = 24
}

public enum Typo {
    public static let windowTitle = Font.system(size: 20, weight: .semibold)
    public static let panelTitle = Font.system(size: 14, weight: .semibold)
    public static let body = Font.system(size: 13, weight: .medium)
    public static let caption = Font.system(size: 12, weight: .regular)
    public static let keyHint = Font.system(size: 12, weight: .semibold)
    /// Цифры, которые меняются на глазах.
    public static let numeric = Font.system(size: 13, weight: .medium).monospacedDigit()
}

/// Настройка «Движение» масштабирует упругость острова.
public enum MotionStyle: String, CaseIterable, Sendable {
    case calm, lively, playful

    public var title: String {
        switch self {
        case .calm: String(localized: "Спокойно")
        case .lively: String(localized: "Живо")
        case .playful: String(localized: "Игриво")
        }
    }

    var islandDamping: Double {
        switch self {
        case .calm: 1.0
        case .lively: 0.72
        case .playful: 0.60
        }
    }

    public static var current: MotionStyle {
        MotionStyle(rawValue: UserDefaults.standard.string(forKey: "app.motion") ?? "") ?? .lively
    }
}

public enum Springs {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Остров: событие железа или жест.
    public static var island: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.40, dampingFraction: MotionStyle.current.islandDamping)
    }
    /// Сброс файла, прилипание окна.
    public static var gesture: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.75)
    }
    /// Панели по хоткею: появляются сразу, почти без перелёта.
    public static var panel: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.25, dampingFraction: 0.90)
    }
    /// Тумблер, выделение строки.
    public static var control: Animation {
        reduceMotion ? .linear(duration: 0.01) : .spring(response: 0.20, dampingFraction: 1.0)
    }
}

extension Color {
    public init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}
