import AppKit
import SwiftUI

/// Оформление окна настроек и меню из строки меню (решение автора 26.11.2026).
/// Остров, панели, тосты и прочие всплывающие поверхности всегда тёмные — тема их не касается.
public enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    /// Тёмный «Остров» — исходный вид.
    case island
    /// «Остров» в светлых цветах.
    case light
    /// «Остров» тёмный или светлый — вслед за системой.
    case auto
    /// Как Системные настройки macOS: родные списки, синее выделение, обычные тумблеры.
    case basic
    /// Liquid Glass: сквозь окно видны обои, карточки стеклянные.
    case glass
    /// Настоящий вид macOS: родные боковая панель, формы и элементы управления, светлый или тёмный по системе.
    case system

    public static let key = "app.theme"
    public static var current: AppTheme { AppTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .island }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .island: String(localized: "Остров")
        case .light: String(localized: "Светлая")
        case .auto: String(localized: "Авто")
        case .basic: String(localized: "Базовая")
        case .glass: String(localized: "Стекло")
        case .system: String(localized: "Системный")
        }
    }

    public var style: ThemeStyle {
        switch self {
        case .island, .light, .auto: .island
        case .basic: .basic
        case .glass: .glass
        case .system: .native
        }
    }

    /// Внешний вид окна. Приложение целиком принудительно тёмное (NSApp.appearance), поэтому «как в системе»
    /// берём из системной настройки явно.
    public var appearance: NSAppearance? {
        switch self {
        case .island: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .auto, .basic, .glass, .system: NSAppearance(named: Self.systemIsDark ? .darkAqua : .aqua)
        }
    }

    public static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

/// Как рисуются компоненты: свои «Остров», похожие на macOS, стеклянные или настоящие системные.
public enum ThemeStyle: Sendable {
    case island, basic, glass, native
    /// Элементы управления — системные (родные тумблеры, кнопки, плитки значков как в Системных настройках).
    public var systemControls: Bool { self == .basic || self == .native }
}

extension EnvironmentValues {
    /// Стиль компонентов. По умолчанию — «Остров»; окно настроек и главное меню ставят его из темы.
    @Entry public var themeStyle: ThemeStyle = .island
}

/// Корень окна настроек и главного меню: стиль компонентов из выбранной темы.
/// Светлое/тёмное задаёт окно (`AppTheme.appearance`), SwiftUI следует за ним.
public struct ThemedRoot<Content: View>: View {
    @AppStorage(AppTheme.key) private var raw = AppTheme.island.rawValue
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let style = (AppTheme(rawValue: raw) ?? .island).style
        // Свои темы: один акцент на всех элементах (сегменты, галочки, ползунки) — как у тумблеров.
        // Системные темы оставляют акцент macOS.
        content.environment(\.themeStyle, style)
            .tint(style.systemControls ? nil : Palette.accent)
    }
}

/// Следит за выбором темы и перекрашивает окно: внешний вид, фон, прозрачность.
public final class ThemeWindowBinder {
    private weak var window: NSWindow?
    private let apply: (NSWindow, AppTheme) -> Void
    private var last: AppTheme?
    // nonisolated(unsafe): токены читаются только в deinit, где обращений больше нет.
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    nonisolated(unsafe) private var systemObserver: NSObjectProtocol?
    private var lastDark: Bool?

    public init(_ window: NSWindow, apply: @escaping (NSWindow, AppTheme) -> Void) {
        self.window = window
        self.apply = apply
        update()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        // Система сменила светлое/тёмное — для «Авто», «Базовой» и «Стекла» перекрашиваемся.
        systemObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// Наблюдатели снимаются вместе с привязкой: иначе каждое открытие окна оставляет два вечных.
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let systemObserver { DistributedNotificationCenter.default().removeObserver(systemObserver) }
    }

    private func update() {
        let theme = AppTheme.current
        let dark = AppTheme.systemIsDark
        guard theme != last || dark != lastDark, let window else { return }
        last = theme
        lastDark = dark
        window.appearance = theme.appearance
        apply(window, theme)
    }
}

extension Color {
    /// Цвет, который сам выбирает светлый или тёмный вариант по внешнему виду места, где нарисован.
    public init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? NSColor(light) : NSColor(dark)
        })
    }
}

/// Фон окна под-стекло: размытые обои за окном.
public struct BehindWindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    public init(_ material: NSVisualEffectView.Material) { self.material = material }
    public func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    public func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}
