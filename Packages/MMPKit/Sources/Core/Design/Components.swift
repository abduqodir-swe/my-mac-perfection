import SwiftUI

// Компоненты дизайн-системы (DESIGN.md → «Компоненты»).

/// Плитка значка: фон — цвет модуля 22%, значок — цвет модуля.
public struct IconTile: View {
    let symbol: String
    let color: Color
    let size: CGFloat

    public init(_ symbol: String, color: Color, size: CGFloat = 32) {
        self.symbol = symbol; self.color = color; self.size = size
    }

    public var body: some View {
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

/// Тумблер 36 × 22, включённый закрашен цветом модуля.
public struct TintedToggleStyle: ToggleStyle {
    let tint: Color
    public init(tint: Color) { self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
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
            .accessibilityValue(configuration.isOn ? "включено" : "выключено")
            .accessibilityAction { configuration.isOn.toggle() }
        }
    }
}

/// Карточка: фон `fill`, скругление 14, строки разделены линией `panelBorder`.
public struct Card<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { i, sub in
                    if i > 0 { Rectangle().fill(Palette.panelBorder).frame(height: 1) }
                    sub
                }
            }
        }
        .background(Palette.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

/// Строка: плитка, название, подпись, элемент управления справа.
public struct Row<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String?
    let leading: Leading
    let trailing: Trailing

    public init(_ title: String, subtitle: String? = nil,
                @ViewBuilder leading: () -> Leading = { EmptyView() },
                @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle
        self.leading = leading(); self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.body).foregroundStyle(Palette.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary)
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
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 5)
    }
}

// MARK: - Кнопки: нажатие сжимает до 0.97 за 100 мс в момент нажатия.

public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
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
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            .padding(.leading, Spacing.xs)
    }
}
