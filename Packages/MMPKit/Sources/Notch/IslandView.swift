import Core
import SwiftUI

/// Контур острова: тело со скруглёнными нижними углами и вогнутыми «ушами» сверху,
/// которыми остров плавно переходит в верхний край экрана — будто растёт из рамки.
nonisolated struct IslandShape: Shape {
    var ear: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let e = min(ear, w / 4, h / 2)
        let b = min(bottom, (w - 2 * e) / 2, max(h - e, 0))
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: e, y: e), control: CGPoint(x: e, y: 0))
        p.addLine(to: CGPoint(x: e, y: h - b))
        p.addQuadCurve(to: CGPoint(x: e + b, y: h), control: CGPoint(x: e, y: h))
        p.addLine(to: CGPoint(x: w - e - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - b), control: CGPoint(x: w - e, y: h))
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - e, y: 0))
        p.closeSubpath()
        return p
    }
}

/// Корневой вид окна острова: окно фиксированного размера, анимируется только остров внутри.
struct IslandRootView: View {
    let model: IslandModel

    var body: some View {
        let size = model.bodySize
        let ear = model.earRadius
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandShape(ear: ear, bottom: model.bottomRadius)
                    .fill(Palette.island)
                    .shadow(color: .black.opacity(model.content.isIdle ? 0 : 0.35), radius: 10, y: 4)
                IslandContentView(model: model)
                    .padding(.horizontal, ear)
            }
            .frame(width: size.width + 2 * ear, height: size.height)
            .opacity(model.visible ? 1 : 0)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Springs.island, value: model.content)
        .animation(Springs.island, value: model.hovering)
        .environment(\.colorScheme, .dark)
    }
}

/// Содержимое появляется чуть позже, чем раздвигается контур: сначала форма, потом смысл.
struct IslandContentView: View {
    let model: IslandModel

    var body: some View {
        ZStack(alignment: .top) {
            switch model.content {
            case .idle:
                Color.clear
            case .wings(let wings):
                WingsView(wings: wings, notch: model.notch, side: IslandModel.side(for: wings))
                    .id(model.revision)
                    .transition(.reveal)
            case .banner(let banner):
                BannerView(banner: banner, notchHeight: model.notch.height)
                    .id(model.revision)
                    .transition(.reveal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

struct WingsView: View {
    let wings: Wings
    let notch: CGSize
    let side: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: wings.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(wings.tint)
                    .fixedSize()
                    .frame(minWidth: 18)
                    .symbolEffect(.bounce, value: wings.symbol)
                if let leading = wings.leading {
                    Text(leading).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.leading, IslandModel.wingPadding)
            .frame(width: side, alignment: .leading)

            Spacer(minLength: notch.width)

            Group {
                switch wings.trailing {
                case .text(let t):
                    Text(t).font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(wings.tint)
                        .lineLimit(1).fixedSize()
                        .contentTransition(.numericText())
                case .meter(let v):
                    WingMeter(value: v, tint: wings.tint)
                case .symbol(let s):
                    Image(systemName: s).font(.system(size: 15, weight: .semibold)).foregroundStyle(wings.tint)
                case nil:
                    EmptyView()
                }
            }
            .padding(.trailing, IslandModel.wingPadding)
            .frame(width: side, alignment: .trailing)
        }
        .frame(height: notch.height + 4)
    }
}

/// Шкала в правом крыле: громкость, яркость.
struct WingMeter: View {
    let value: Double
    let tint: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.2))
            Capsule().fill(tint).frame(width: 58 * max(0, min(1, value)))
        }
        .frame(width: 58, height: 5)
        .animation(Springs.control, value: value)
    }
}

struct BannerView: View {
    let banner: Banner
    let notchHeight: CGFloat

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: banner.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(banner.tint)
                .symbolEffect(.bounce, value: banner.text)
            Text(banner.text).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
        }
        .padding(.horizontal, Spacing.xxl)
        .frame(height: IslandModel.bannerBand)
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
    }
}

extension AnyTransition {
    /// Проявление содержимого острова: из лёгкого размытия и чуть меньшего масштаба, с задержкой
    /// после раскрытия контура. Уходит быстро, чтобы контур сжимался уже пустым.
    static var reveal: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: RevealModifier(progress: 0), identity: RevealModifier(progress: 1))
                .animation(Springs.island.delay(0.07)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

struct RevealModifier: ViewModifier {
    let progress: Double
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .scaleEffect(0.85 + 0.15 * progress, anchor: .top)
            .blur(radius: (1 - progress) * 6)
    }
}
