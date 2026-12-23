import Core
import SwiftUI

/// Тост зарядки. Всё движение — функция времени от начала показа, поэтому пример в настройках
/// можно остановить на любом кадре.
struct ChargeToastView: View {
    let event: HUDEvent
    let style: ChargeStyle
    let glow: HUDGlow
    let start: Date
    /// Стоящий кадр (карточки, «Уменьшить движение»); nil — идёт.
    var frozen: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: frozen != nil)) { tl in
            let t = frozen ?? max(0, tl.date.timeIntervalSince(start))
            Group {
                switch style {
                case .liquid: LiquidCharge(event: event, glow: glow, t: t)
                case .battery: BatteryCharge(event: event, glow: glow, t: t)
                // Поток рисует остров; если его нет — пилюля.
                case .pill, .stream: PillCharge(event: event, glow: glow, t: t)
                }
            }
            .offset(x: event.mood == .critical ? Self.shake(t) : 0)
        }
    }

    /// Критический заряд: тост дважды вздрагивает.
    static func shake(_ t: Double) -> CGFloat {
        let k = t - 0.5
        guard k > 0, k < 1.1 else { return 0 }
        return CGFloat(sin(k * 34) * 9 * (1 - k / 1.1))
    }

    /// Плавный ход 0…1 с замедлением.
    static func ease(_ t: Double, from: Double, for d: Double) -> Double {
        let k = min(max((t - from) / d, 0), 1)
        return 1 - pow(1 - k, 3)
    }

    /// Значок трижды «бьётся» после появления.
    static func beat(_ t: Double, _ mood: ChargeMood) -> CGFloat {
        guard mood != .unplugged, t > 0.4, t < 2.8 else { return 1 }
        return 1 + 0.14 * CGFloat(pow(sin((t - 0.4) * .pi / 0.8), 2))
    }
}

/// Контур пилюли от левого верхнего угла по часовой стрелке: по нему бежит уровень.
nonisolated struct PillOutline: Shape {
    func path(in r: CGRect) -> Path {
        let k = r.height / 2
        var p = Path()
        p.move(to: CGPoint(x: r.minX + k, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - k, y: r.minY))
        p.addArc(center: CGPoint(x: r.maxX - k, y: r.midY), radius: k, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + k, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + k, y: r.midY), radius: k, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Пилюля в две строки, уровень заряда бежит по рамке.
private struct PillCharge: View {
    let event: HUDEvent
    let glow: HUDGlow
    let t: Double

    var body: some View {
        let mood = event.mood ?? .plugged, c = mood.color, percent = event.battery ?? 0
        let level = Double(percent) / 100 * ChargeToastView.ease(t, from: 0.25, for: 1.0)
        let line = StrokeStyle(lineWidth: 5, lineCap: .round)
        HStack(spacing: 16) {
            Image(systemName: mood.symbol).font(.system(size: 26, weight: .semibold)).foregroundStyle(c)
                .scaleEffect(ChargeToastView.beat(t, mood))
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(event.title ?? "") · \(percent)%")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                if let note = event.note {
                    Text(note).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .lineLimit(1).fixedSize()
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.25), value: event)
        }
        .padding(.leading, 26).padding(.trailing, 34)
        .frame(height: 74)
        .background(Color(white: 0.06).opacity(0.92), in: Capsule())
        .overlay {
            ZStack {
                PillOutline().stroke(Color.white.opacity(0.14), style: line)
                PillOutline().trim(from: 0, to: level).stroke(c, style: line).hudGlow(glow, c, scale: 0.9)
                // Блик бежит по заполненной части, пока идёт энергия.
                if mood.flows, t > 1.1 {
                    let head = ((t - 1.1) / 1.5).truncatingRemainder(dividingBy: 1) * (level + 0.12)
                    PillOutline().trim(from: max(0, head - 0.12), to: min(max(head, 0), level))
                        .stroke(Color.white.opacity(0.85), style: line).blur(radius: 1.5)
                }
            }
            .padding(2.5)
        }
        .shadow(color: .black.opacity(0.35), radius: 16, y: 7)
    }
}

/// Круг, который наполняется волной; пока идёт энергия — с пузырьками.
private struct LiquidCharge: View {
    let event: HUDEvent
    let glow: HUDGlow
    let t: Double
    private static let side: CGFloat = 164

    var body: some View {
        let mood = event.mood ?? .plugged, c = mood.color, percent = event.battery ?? 0
        let k = ChargeToastView.ease(t, from: 0.15, for: 1.5)
        VStack(spacing: 12) {
            Canvas { ctx, size in
                let r = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
                ctx.clip(to: Path(ellipseIn: r))
                ctx.fill(Path(r), with: .color(Color(white: 0.06).opacity(0.86)))
                let top = r.maxY - r.height * CGFloat(Double(percent) / 100 * k)
                // Волна сперва плещется, потом успокаивается.
                let amp = 3 + 7 * CGFloat(1 - k)
                // Белая жидкость (от батареи) — полупрозрачная, иначе белая цифра на ней теряется.
                let dim = mood == .unplugged ? 0.42 : 1
                for (phase, speed, lift, full) in [(0.0, 2.6, -5.0, 0.45), (1.9, 3.8, 0.0, 0.95)] {
                    let alpha = full * dim
                    var p = Path()
                    p.move(to: CGPoint(x: r.minX, y: r.maxY))
                    var x = r.minX
                    while x <= r.maxX {
                        p.addLine(to: CGPoint(x: x, y: top + lift + amp * CGFloat(sin(Double(x) / 21 + t * speed + phase))))
                        x += 3
                    }
                    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                    p.closeSubpath()
                    ctx.fill(p, with: .linearGradient(Gradient(colors: [c.opacity(alpha), c.opacity(alpha * 0.72)]),
                                                      startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: r.maxY)))
                }
                guard mood.flows else { return }
                for i in 0..<9 {
                    let life = 1.3 + Double(i % 4) * 0.28
                    let q = ((t + Double(i) * 0.37) / life).truncatingRemainder(dividingBy: 1)
                    let y = r.maxY - (r.maxY - top) * CGFloat(q)
                    guard y > top + 4 else { continue }
                    let x = r.midX + CGFloat(i - 4) * 15 + 4 * CGFloat(sin(t * 3 + Double(i)))
                    let d = 3 + CGFloat(i % 3) * 2
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)), with: .color(.white.opacity(0.65 * (1 - q))))
                }
            }
            .frame(width: Self.side, height: Self.side)
            .overlay { Circle().strokeBorder(c, lineWidth: 4).hudGlow(glow, c, scale: 1.2) }
            .overlay {
                Text(verbatim: "\(percent)").font(.system(size: 54, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 4, y: 1)
            }
            ChargeCaption(event: event)
        }
    }
}

/// Большая батарейка: заполняется, затем по ней пробегает блик.
private struct BatteryCharge: View {
    let event: HUDEvent
    let glow: HUDGlow
    let t: Double

    var body: some View {
        let mood = event.mood ?? .plugged, c = mood.color, percent = event.battery ?? 0
        let level = CGFloat(Double(percent) / 100 * ChargeToastView.ease(t, from: 0.15, for: 1.1))
        let inner = CGSize(width: 212, height: 90)
        VStack(spacing: 12) {
            HStack(spacing: 5) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: min(17, max(7, inner.width * level / 2)), style: .continuous)
                        .fill(LinearGradient(colors: [c, c.opacity(0.78)], startPoint: .top, endPoint: .bottom))
                        .opacity(mood == .unplugged ? 0.42 : 1)
                        .frame(width: max(14, inner.width * level))
                        .overlay {
                            // Две пробежки блика — пока идёт энергия.
                            if mood.flows, t > 1.1, t < 3.1 {
                                let q = CGFloat((t - 1.1).truncatingRemainder(dividingBy: 1))
                                Rectangle().fill(.white.opacity(0.4)).frame(width: 34).rotationEffect(.degrees(16)).scaleEffect(y: 1.6)
                                    .offset(x: (q - 0.5) * (inner.width * level + 90))
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: min(17, max(7, inner.width * level / 2)), style: .continuous))
                }
                .frame(width: inner.width, height: inner.height, alignment: .leading)
                .padding(7)
                .background(Color(white: 0.06).opacity(0.7), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white, lineWidth: 5).padding(-3))
                .overlay {
                    HStack(spacing: 6) {
                        if mood != .unplugged {
                            Image(systemName: mood.flows ? "bolt.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 30, weight: .bold)).scaleEffect(ChargeToastView.beat(t, mood))
                        }
                        Text(verbatim: "\(percent)").font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                }
                UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 7, topTrailing: 7)).fill(.white).frame(width: 9, height: 36)
                    .padding(.leading, 3)
            }
            .hudGlow(glow, c, scale: 1.1)
            ChargeCaption(event: event)
        }
    }
}

/// Подпись под кругом и батарейкой: состояние и сколько осталось.
private struct ChargeCaption: View {
    let event: HUDEvent

    var body: some View {
        VStack(spacing: 2) {
            Text(event.title ?? "").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
            if let note = event.note {
                Text(note).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .lineLimit(1).fixedSize()
        .hudBackdrop(.none, in: Rectangle())
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.25), value: event)
    }
}
