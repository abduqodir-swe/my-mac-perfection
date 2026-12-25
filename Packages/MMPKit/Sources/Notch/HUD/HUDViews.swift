import Core
import SwiftUI

extension View {
    /// Свечение цветом шкалы. `scale` — во сколько раз крупнее обычного (у цифры и кольца больше, чем у полоски).
    @ViewBuilder
    func hudGlow(_ glow: HUDGlow, _ color: Color, scale: CGFloat = 1) -> some View {
        switch glow {
        case .none: self
        case .soft: shadow(color: color.opacity(0.75), radius: 5 * scale)
        case .strong:
            shadow(color: color.opacity(0.9), radius: 4 * scale)
                .shadow(color: color.opacity(0.75), radius: 14 * scale)
        }
    }

    /// Фон тоста. Без фона — тонкая тёмная тень, чтобы белое читалось и на белом окне.
    @ViewBuilder
    func hudBackdrop<S: InsettableShape>(_ backdrop: HUDBackdrop, in shape: S) -> some View {
        switch backdrop {
        case .none:
            shadow(color: .black.opacity(0.7), radius: 1, y: 0.5).shadow(color: .black.opacity(0.5), radius: 5, y: 1)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 3)
        case .glass:
            liquidGlass(.tinted(.black.opacity(0.3)), in: shape)
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        case .black:
            background(Color.black.opacity(0.88), in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        }
    }
}

private let hudSpring = Animation.spring(response: 0.22, dampingFraction: 0.8)

/// Сплошная шкала: горизонтальная или вертикальная.
struct HUDTrack: View {
    let ink: HUDInk
    var axis: Axis = .horizontal
    let length: CGFloat
    let thickness: CGFloat
    /// Скругление; nil — капсула.
    var radius: CGFloat?
    var glowScale: CGFloat = 1
    var empty = Color.white.opacity(0.2)

    var body: some View {
        let vertical = axis == .vertical
        let size = CGSize(width: vertical ? thickness : length, height: vertical ? length : thickness)
        let r = radius ?? thickness / 2
        let filled = ink.value <= 0 ? 0 : max(radius == nil ? thickness : 0, length * ink.value)
        let start: Alignment = vertical ? .bottom : .leading
        ZStack(alignment: start) {
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(empty)
            LinearGradient(stops: ink.stops, startPoint: vertical ? .bottom : .leading, endPoint: vertical ? .top : .trailing)
                .frame(width: size.width, height: size.height)
                .mask(alignment: start) {
                    RoundedRectangle(cornerRadius: radius == nil ? r : 0, style: .continuous)
                        .frame(width: vertical ? thickness : filled, height: vertical ? filled : thickness)
                }
                .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
                .hudGlow(ink.look.glow, ink.tip, scale: glowScale)
        }
        .frame(width: size.width, height: size.height)
        .animation(hudSpring, value: ink.value)
    }
}

/// Шкала из 16 сегментов. Крайний заполненный чуть выше и светится — видно, куда сдвинулось значение.
/// Части сегмента заполняются долей (шаги ½ и ¼).
struct SegmentedMeter: View {
    let ink: HUDInk
    static let count = 16

    var body: some View {
        let v = ink.value * Double(Self.count)
        let lead = Int(v.rounded(.up)) - 1
        HStack(spacing: 1.5) {
            ForEach(0..<Self.count, id: \.self) { i in
                let fill = min(max(v - Double(i), 0), 1)
                let color = ink.color(at: (Double(i) + 0.5) / Double(Self.count))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.16))
                    GeometryReader { g in
                        Capsule().fill(color).frame(width: g.size.width * fill)
                    }
                }
                .frame(height: i == lead ? 9 : 6)
                .hudGlow(i == lead ? ink.look.glow : .none, color, scale: 0.7)
            }
        }
        .frame(width: IslandModel.meterWidth, height: 10)
        .animation(.spring(response: 0.22, dampingFraction: 0.75), value: ink.value)
    }
}

/// Нижняя кромка острова от левого «уха» до правого — по ней бежит свет.
nonisolated struct IslandRimShape: Shape {
    var ear: CGFloat
    var bottom: CGFloat
    /// Высота капли-подбородка под серединой острова; 0 — кромка прямая.
    var chin: CGFloat = 0
    /// Остров внутри холста побольше: его размер и к чему прижат (0,5 — середина, 1 — правый край). nil — во весь холст.
    var island: CGSize?
    var anchor: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        guard let island else { return rim(rect.size) }
        return rim(island).offsetBy(dx: (rect.width - island.width) * anchor, dy: 0)
    }

    private func rim(_ size: CGSize) -> Path {
        let w = size.width, h = size.height
        let e = min(ear, w / 4), b = min(bottom, (w - 2 * e) / 2, h)
        var p = Path()
        p.move(to: CGPoint(x: e, y: h - b))
        p.addQuadCurve(to: CGPoint(x: e + b, y: h), control: CGPoint(x: e, y: h))
        if chin > 0 {
            let c = w / 2, half = MigGeometry.chinHalfWidth(chin)
            // Пока остров ещё узкий, капля может задеть скругление — тогда кромка остаётся прямой.
            if c - half >= e + b, c + half <= w - e - b {
                p.addLine(to: CGPoint(x: c - half, y: h))
                MigGeometry.addChin(to: &p, center: c, edge: h, bottom: h + chin, half: half)
            }
        }
        p.addLine(to: CGPoint(x: w - e - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - b), control: CGPoint(x: w - e, y: h))
        return p
    }
}

struct IslandRim: View {
    let ink: HUDInk
    let ear: CGFloat
    let bottom: CGFloat
    var chin: CGFloat = 0
    var island: CGSize?
    var anchor: CGFloat = 0.5
    /// Ширина холста, когда остров меньше него.
    var canvas: CGFloat = 1

    var body: some View {
        let shape = IslandRimShape(ear: ear, bottom: bottom, chin: chin, island: island, anchor: anchor)
        // Цвета раскладываются по острову, а не по холсту.
        let w = (island?.width ?? canvas) / canvas, x = (1 - w) * anchor
        let line = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        ZStack {
            shape.stroke(Color.white.opacity(0.16), style: line)
            shape.trim(from: 0, to: ink.value)
                .stroke(LinearGradient(stops: ink.stops, startPoint: UnitPoint(x: x, y: 0.5), endPoint: UnitPoint(x: x + w, y: 0.5)), style: line)
                .hudGlow(ink.look.glow, ink.tip)
        }
        .animation(hudSpring, value: ink.value)
        // Пружина шкалы — только для шкалы: место полоски ведёт остров.
        .geometryGroup()
        .allowsHitTesting(false)
    }
}

/// Полоска на самом острове. Вид стоит всегда и лишь проявляется: вставленный заново, он сразу занял бы
/// конечную ширину, пока остров ещё растёт. Размер ведёт сам, той же пружиной, что и остров, а холст
/// неподвижен: иначе SwiftUI анимировал бы ещё и его место, и полоска отставала бы от края.
/// С Мигом огибает его подбородок — высоту берёт у него каждый кадр.
struct IslandRimLayer: View, Animatable {
    let ink: HUDInk?
    /// Размер острова вместе с «ушами».
    var size: CGSize
    var ear: CGFloat
    var bottom: CGFloat
    /// Остров прижат к правому краю экрана.
    var trailing = false
    var mig: MigBrain?
    var frozen = false
    /// Что показывали последним — с этим полоска и гаснет.
    @State private var last: HUDInk?
    /// Часы идут, пока полоска видна и чуть дольше: подбородок убирается вместе с ней.
    @State private var live = false

    nonisolated var animatableData: AnimatablePair<CGSize.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(size.animatableData, AnimatablePair(ear, bottom)) }
        set { size.animatableData = newValue.first; ear = newValue.second.first; bottom = newValue.second.second }
    }

    var body: some View {
        let shown = ink ?? last ?? HUDInk(.plain(glow: .none), value: 0, tint: .clear)
        let run = mig != nil && !frozen && (live || ink != nil)
        TimelineView(.animation(minimumInterval: run ? mig?.interval : 1, paused: !run)) { _ in
            IslandRim(ink: shown, ear: ear, bottom: bottom, chin: mig?.chinHeight ?? 0,
                      island: size, anchor: trailing ? 1 : 0.5, canvas: IslandWindow.size.width)
        }
        .frame(width: IslandWindow.size.width, height: IslandWindow.size.height)
        .opacity(ink == nil ? 0 : 1)
        .onChange(of: ink, initial: true) { _, new in if let new { last = new } }
        .task(id: ink == nil) {
            if ink != nil { live = true; return }
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { live = false }
        }
    }
}

/// Кольцо со значком и числом внутри.
struct HUDRing: View {
    let ink: HUDInk
    let event: HUDEvent
    static let side: CGFloat = 104

    var body: some View {
        // У куска цвета и перехода круглый конец залез бы на чужой цвет у верхней точки.
        let cap: CGLineCap = ink.isZoned || ink.isGradient ? .butt : .round
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: 8)
            Circle().trim(from: 0, to: ink.value)
                .stroke(AngularGradient(stops: ink.stops, center: .center), style: StrokeStyle(lineWidth: 8, lineCap: cap))
                .rotationEffect(.degrees(-90))
                .hudGlow(ink.look.glow, ink.tip, scale: 1.1)
            VStack(spacing: 1) {
                Image(systemName: event.symbol).font(.system(size: 26, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if let p = event.percent {
                    Text(verbatim: "\(p)").font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(p)))
                }
            }
            .foregroundStyle(.white)
        }
        .frame(width: Self.side, height: Self.side)
        .animation(hudSpring, value: ink.value)
    }
}

/// Тост HUD целиком (кроме линии у края экрана — у неё свой вид `HUDEdge`).
struct HUDToastView: View {
    let event: HUDEvent
    let look: HUDLook

    var body: some View {
        let ink = HUDInk(look, event)
        switch look.form {
        case .digit: digit(ink)
        case .vertical: vertical(ink)
        case .ring: ring(ink)
        default: capsule(ink)
        }
    }

    private var symbol: some View {
        Image(systemName: event.symbol).contentTransition(.symbolEffect(.replace)).foregroundStyle(.white)
    }

    private func capsule(_ ink: HUDInk) -> some View {
        HStack(spacing: 12) {
            symbol.font(.system(size: 19, weight: .semibold)).frame(width: 28)
            if let title = event.title {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            }
            if event.value != nil {
                HUDTrack(ink: ink, length: event.title == nil ? 190 : 110, thickness: 7)
            }
            if let p = event.percent {
                Text(verbatim: "\(p)%").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(p)))
                    .frame(width: 42, alignment: .trailing)
                    .animation(hudSpring, value: p)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .hudBackdrop(look.backdrop, in: Capsule())
    }

    private func vertical(_ ink: HUDInk) -> some View {
        VStack(spacing: 9) {
            Text(verbatim: "\(event.percent ?? 0)").font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white).contentTransition(.numericText(value: Double(event.percent ?? 0)))
                .animation(hudSpring, value: event.percent)
            HUDTrack(ink: ink, axis: .vertical, length: 170, thickness: 38, radius: 15, glowScale: 0.8)
            symbol.font(.system(size: 18, weight: .semibold)).frame(height: 22)
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        .hudBackdrop(look.backdrop, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    @ViewBuilder private func ring(_ ink: HUDInk) -> some View {
        if let title = event.title {
            VStack(spacing: 12) {
                HUDRing(ink: ink, event: event)
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            }
            .padding(18)
            .hudBackdrop(look.backdrop, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        } else {
            HUDRing(ink: ink, event: event).padding(16).hudBackdrop(look.backdrop, in: Circle())
        }
    }

    private func digit(_ ink: HUDInk) -> some View {
        // У нового устройства число — это заряд; пока он неизвестен, показываем только имя.
        let number = event.kind == HUDEvent.device ? event.battery : event.percent
        return VStack(spacing: 0) {
            if let title = event.title {
                HStack(spacing: 10) {
                    if number == nil { symbol.font(.system(size: 26, weight: .semibold)) }
                    Text(title).font(.system(size: number == nil ? 26 : 17, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
            }
            if let number {
                HStack(spacing: 16) {
                    symbol.font(.system(size: 46, weight: .semibold)).frame(width: 66)
                    Text(verbatim: "\(number)")
                        .font(.system(size: 92, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(LinearGradient(colors: ink.isGradient ? [ink.color(at: 0), ink.tip] : [ink.tip, ink.tip],
                                                        startPoint: .leading, endPoint: .trailing))
                        .contentTransition(.numericText(value: Double(number)))
                        .hudGlow(look.glow, ink.tip, scale: 1.4)
                        // Место под две цифры: значок не прыгает между 9 и 10.
                        .frame(minWidth: 112, alignment: .leading)
                        .animation(hudSpring, value: number)
                }
                .frame(height: 96)
            }
        }
        .padding(.horizontal, 26).padding(.vertical, event.title == nil ? 4 : 14)
        .hudBackdrop(look.backdrop, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}

/// Линия вдоль края экрана во всю его длину.
struct HUDEdge: View {
    let event: HUDEvent
    let look: HUDLook
    var thickness: CGFloat = 6

    var body: some View {
        let side = look.place.side, vertical = side == .left || side == .right
        GeometryReader { g in
            HUDTrack(ink: HUDInk(look, event), axis: vertical ? .vertical : .horizontal,
                     length: vertical ? g.size.height : g.size.width, thickness: thickness, radius: 0,
                     glowScale: 1.3, empty: Color(white: 0.5).opacity(0.35))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side.alignment)
        }
    }
}

// MARK: Появление

extension HUDArrival {
    var animation: Animation? {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .easeOut(duration: 0.15) }
        return switch self {
        case .instant: nil
        case .slide: .spring(response: 0.38, dampingFraction: 0.82)
        case .spring: .spring(response: 0.36, dampingFraction: 0.55)
        case .blur: .easeOut(duration: 0.28)
        case .drop: .spring(response: 0.45, dampingFraction: 0.72)
        }
    }

    /// Уходит любой тост быстро и без пружин.
    static let leaving = Animation.easeOut(duration: 0.16)

    func transition(from entry: CGSize) -> AnyTransition {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .opacity }
        return switch self {
        case .instant: .opacity
        case .slide: .offset(entry).combined(with: .opacity)
        case .spring: .asymmetric(insertion: .scale(scale: 0.5).combined(with: .opacity), removal: .opacity)
        case .blur: .modifier(active: HUDHaze(k: 1), identity: HUDHaze(k: 0))
        case .drop: .asymmetric(insertion: .modifier(active: HUDDrip(k: 0), identity: HUDDrip(k: 1)), removal: .opacity)
        }
    }
}

private struct HUDHaze: ViewModifier {
    let k: Double
    func body(content: Content) -> some View {
        content.blur(radius: 16 * k).scaleEffect(1 - 0.08 * k).opacity(1 - k)
    }
}

/// Капля в середине растекается в стороны, пока не откроет весь тост.
private struct HUDDrip: ViewModifier {
    let k: Double
    /// Запас вокруг тоста: маска не должна срезать свечение и тень.
    private static let bleed: CGFloat = 60

    func body(content: Content) -> some View {
        content
            .mask {
                GeometryReader { g in
                    let full = CGSize(width: g.size.width + 2 * Self.bleed, height: g.size.height + 2 * Self.bleed)
                    let start = min(g.size.height, g.size.width, 40)
                    RoundedRectangle(cornerRadius: k > 0.98 ? 0 : 40, style: .continuous)
                        .frame(width: max(0, start + (full.width - start) * k), height: max(0, start + (full.height - start) * min(1, k * 1.6)))
                        .position(x: g.size.width / 2, y: g.size.height / 2)
                }
            }
            .scaleEffect(0.8 + 0.2 * k)
    }
}
