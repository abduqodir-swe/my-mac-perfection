import SwiftUI

// Токены направления «Остров» (DESIGN.md). Стартовые значения, подгоняются по ходу.

public enum Palette {
    public static let island = Color.black
    public static let panel = Color(hex: 0x101014).opacity(0.80)
    public static let panelSolid = Color(hex: 0x121216)
    public static let panelBorder = Color.white.opacity(0.09)
    public static let fill = Color.white.opacity(0.07)
    public static let fillStrong = Color.white.opacity(0.13)
    public static let textPrimary = Color(hex: 0xF5F5F7)
    public static let textSecondary = Color.white.opacity(0.58)
    public static let accent = Color(hex: 0xFFB020)
    public static let onAccent = Color(hex: 0x231600)
    public static let selection = Color(hex: 0xFFB020).opacity(0.17)
    public static let selectionText = Color(hex: 0xFFD27A)
    public static let success = Color(hex: 0x4ADE80)
    public static let danger = Color(hex: 0xFF453A)
    public static let warning = Color(hex: 0xFFB020)
}

/// Цвет модуля. Используется только в плитке значка, тумблере и заголовке модуля.
public enum ModuleColor: String, CaseIterable, Sendable {
    case clipboard, finder, notch, windows, capture, cleaner, input, launcher, system

    public var color: Color {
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
        }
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
        case .calm: "Спокойно"
        case .lively: "Живо"
        case .playful: "Игриво"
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
