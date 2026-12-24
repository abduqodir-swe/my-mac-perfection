import AppKit
import SwiftUI

// Компоненты дизайн-системы (DESIGN.md → «Компоненты»).

/// Плитка значка: фон — цвет модуля 22%, значок — цвет модуля.
public struct IconTile: View {
    let symbol: String
    let color: Color
    let size: CGFloat
    @Environment(\.themeStyle) private var style

    public init(_ symbol: String, color: Color, size: CGFloat = 32) {
        self.symbol = symbol; self.color = color; self.size = size
    }

    public var body: some View {
        if style.systemControls {
            // Как в Системных настройках: сплошной цветной квадрат и белый значок.
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(color.gradient)
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.52, weight: .medium))
                        .foregroundStyle(.white)
                )
                .accessibilityHidden(true)
        } else {
            tile
        }
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: size >= 40 ? Radius.card : Radius.tile, style: .continuous)
            .fill(color.opacity(0.22))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(color)
            )
            .accessibilityHidden(true)
    }
}

/// Тумблер 36 × 22, включённый закрашен акцентом. Цвет модуля живёт только в его значке,
/// поэтому `tint` больше не используется (параметр оставлен для совместимости вызовов).
public struct TintedToggleStyle: ToggleStyle {
    let tint: Color
    public init(tint: Color = Palette.accent) { self.tint = Palette.accent }

    public func makeBody(configuration: Configuration) -> some View {
        ThemedToggle(configuration: configuration, tint: tint)
    }
}

private struct ThemedToggle: View {
    let configuration: ToggleStyleConfiguration
    let tint: Color
    @Environment(\.themeStyle) private var style

    var body: some View {
        if style.systemControls {
            // Родной тумблер macOS с системным акцентом.
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        } else {
            own
        }
    }

    private var own: some View {
        HStack(spacing: Spacing.s) {
            configuration.label
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? tint : Palette.fillStrong)
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            }
            .frame(width: 36, height: 22)
            .animation(Springs.control, value: configuration.isOn)
            .contentShape(Capsule())
            .onTapGesture { configuration.isOn.toggle() }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(configuration.isOn ? String(localized: "включено") : String(localized: "выключено"))
            .accessibilityAction { configuration.isOn.toggle() }
        }
    }
}

/// Карточка: фон `fill`, скругление 14, строки разделены линией `panelBorder`.
public struct Card<Content: View>: View {
    let content: Content
    @Environment(\.themeStyle) private var style
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        if style == .native {
            // Внутри SettingsForm это настоящая секция формы macOS.
            Section { content }
        } else {
            own
        }
    }

    @ViewBuilder private var own: some View {
        let stack = VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { i, sub in
                    if i > 0 {
                        if style.systemControls {
                            // Разделитель с отступом слева, как в Системных настройках.
                            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1).padding(.horizontal, 10)
                        } else {
                            Rectangle().fill(Palette.panelBorder).frame(height: 1)
                        }
                    }
                    sub
                }
            }
        }
        switch style {
        case .island:
            stack.background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        case .basic, .native:
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            stack.background(Color.primary.opacity(0.035), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        case .glass:
            stack.liquidGlass(in: RoundedRectangle(cornerRadius: Radius.card + 2, style: .continuous))
        }
    }
}

/// Строка: плитка, название, подпись, элемент управления справа.
public struct Row<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String?
    /// Подробности за значком ⓘ сразу после названия.
    let info: String?
    let leading: Leading
    let trailing: Trailing

    public init(_ title: String, subtitle: String? = nil, info: String? = nil,
                @ViewBuilder leading: () -> Leading = { EmptyView() },
                @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.info = info
        self.leading = leading(); self.trailing = trailing()
    }

    @Environment(\.themeStyle) private var style

    public var body: some View {
        if style == .native {
            // Строка формы macOS: форма сама даёт отступы и разделители.
            HStack(spacing: Spacing.s) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                        if let info { InfoButton(info) }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Spacing.s)
                trailing
            }
        } else {
            own
        }
    }

    private var own: some View {
        let basic = style == .basic
        return HStack(spacing: Spacing.m) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(basic ? .system(size: 13) : Typo.body)
                        .foregroundStyle(basic ? Color.primary : Palette.textPrimary)
                    if let info { InfoButton(info) }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(basic ? .system(size: 11) : Typo.caption)
                        .foregroundStyle(basic ? Color.secondary : Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Spacing.s)
            trailing
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
    }
}

/// Клавиша-подсказка.
public struct KeyHint: View {
    let keys: String
    public init(_ keys: String) { self.keys = keys }
    public var body: some View {
        Text(keys)
            .font(Typo.keyHint)
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.fillStrong, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Точка состояния. Всегда рядом со словом: состояние не передаётся одним цветом.
public struct StatusDot: View {
    let color: Color
    public init(_ color: Color) { self.color = color }
    public var body: some View {
        Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// Шкала: высота 5, фон белый 20%, заполнение — акцент.
public struct Meter: View {
    let value: Double
    let tint: Color
    public init(_ value: Double, tint: Color = Palette.accent) { self.value = value; self.tint = tint }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.fillStrong)
                Capsule().fill(tint).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 5)
    }
}

// MARK: - Кнопки: нажатие сжимает до 0.97 за 100 мс в момент нажатия.

/// Кнопка в стиле macOS: белая (в тёмной — светлее фона) с тонкой рамкой, или залитая акцентом.
private struct NativeButton: View {
    let configuration: ButtonStyleConfiguration
    let kind: Int // 0 — главная, 1 — обычная, 2 — опасная
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(kind == 0 ? Color.white : (kind == 2 ? Color.red : Color.primary))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background {
                if kind == 0 {
                    shape.fill(Color.accentColor.gradient)
                } else {
                    shape.fill(Color(light: .white, dark: Color.white.opacity(0.16)))
                        .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(kind == 0 ? 0 : 0.1), lineWidth: 0.5))
            .brightness(configuration.isPressed ? -0.06 : 0)
            .opacity(enabled ? 1 : 0.5)
    }
}

private struct StyledButton<Own: View>: View {
    let configuration: ButtonStyleConfiguration
    let kind: Int
    let own: Own
    @Environment(\.themeStyle) private var style

    var body: some View {
        if style.systemControls { NativeButton(configuration: configuration, kind: kind) } else { own }
    }
}

public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: 0, own: own(configuration))
    }
    private func own(_ configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.body)
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, Spacing.l)
            .frame(height: 30)
            .background(Palette.accent, in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

public struct SecondaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: 1, own: own(configuration))
    }
    private func own(_ configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.body)
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, Spacing.m)
            .frame(height: 28)
            .background(Palette.fillStrong, in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

public struct DangerButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: 2, own: own(configuration))
    }
    private func own(_ configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.body)
            .foregroundStyle(Palette.danger)
            .padding(.horizontal, Spacing.m)
            .frame(height: 28)
            .background(Palette.fill, in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle { public static var primary: PrimaryButtonStyle { .init() } }
extension ButtonStyle where Self == SecondaryButtonStyle { public static var secondary: SecondaryButtonStyle { .init() } }
extension ButtonStyle where Self == DangerButtonStyle { public static var danger: DangerButtonStyle { .init() } }

/// Заголовок группы над карточкой.
public struct SectionLabel: View {
    let text: String
    @Environment(\.themeStyle) private var style
    public init(_ text: String) { self.text = text }
    public var body: some View {
        if style.systemControls {
            // Заголовки групп в Системных настройках — жирные, основного цвета.
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                .padding(.leading, Spacing.xs).padding(.top, 2)
        } else {
            Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .padding(.leading, Spacing.xs)
        }
    }
}
