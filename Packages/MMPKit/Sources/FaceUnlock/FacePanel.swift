import AVFoundation
import Core
import SwiftUI

/// Окно камеры: лицо в круге, вокруг кольцо из делений, под ним одна фраза — что сделать сейчас.
struct FacePanel: View {
    let scan: FaceScan
    let close: () -> Void

    var body: some View {
        VStack(spacing: Spacing.xl) {
            FaceRing(scan: scan)
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 44, alignment: .top)

            #if DEBUG
            if scan.mode == .test { level }
            #endif

            HStack {
                Spacer()
                if scan.phase == .finished || scan.mode == .test {
                    Button("Готово") { close() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                } else {
                    Button("Отмена") { close() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                    if scan.canFinish {
                        Button("Закончить") { scan.finish() }.buttonStyle(.primary)
                    }
                }
            }
        }
        .padding(Spacing.xxl)
        .frame(width: 380)
        .background(Palette.window)
        .task { await scan.start() }
        .onDisappear { scan.stop() }
        .onChange(of: scan.cancelled) { close() }
    }

    #if DEBUG
    /// Сходство числом и отметка порога — только в dev-сборке.
    private var level: some View {
        VStack(spacing: Spacing.xs) {
            GeometryReader { g in
                Meter(Double(scan.score), tint: FaceRing.tint(scan.gate))
                Rectangle().fill(Palette.textPrimary).frame(width: 2, height: 11)
                    .offset(x: g.size.width * Double(FaceMatcher.threshold) - 1, y: -3)
            }
            .frame(height: 5)
            Text(verbatim: "\(Int((max(scan.score, 0) * 100).rounded())) / \(Int(FaceMatcher.threshold * 100))")
                .font(Typo.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
            Text(verbatim: scan.reading)
                .font(Typo.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                .lineLimit(1).fixedSize()
        }
        .padding(.horizontal, Spacing.l)
    }
    #endif

    private var title: String {
        switch scan.phase {
        case .starting: return ""
        case .failed(let why): return why
        case .finished: return String(localized: "Лицо записано")
        case .running: break
        }
        #if DEBUG
        if scan.mode == .test {
            switch scan.gate {
            case .looking: return "Ищу лицо"
            case .open: return "Это ты"
            case .waiting: return "Это ты. Моргни"
            case .closed: return "Это ты. Открой глаза"
            case .away: return "Это ты. Посмотри на экран"
            case .photo: return "Это снимок"
            case .unsure: return "Не уверен"
            case .stranger: return "Не ты"
            }
        }
        #endif
        switch scan.hint {
        case .ok: break
        case .noFace: return String(localized: "Лица не видно")
        case .manyFaces: return String(localized: "В кадре несколько лиц")
        case .closer: return String(localized: "Сядь ближе")
        case .dark: return String(localized: "Слишком темно")
        case .straight: return String(localized: "Посмотри прямо в камеру")
        case .back: return String(localized: "Слишком сильно, поверни обратно")
        case .stranger: return String(localized: "Это другой человек")
        }
        switch scan.way {
        case nil: return String(localized: "Посмотри прямо в камеру")
        case .up: return String(localized: "Подними голову")
        case .upRight: return String(localized: "Подними голову и поверни вправо")
        case .right: return String(localized: "Поверни голову вправо")
        case .downRight: return String(localized: "Опусти голову и поверни вправо")
        case .down: return String(localized: "Опусти голову")
        case .downLeft: return String(localized: "Опусти голову и поверни влево")
        case .left: return String(localized: "Поверни голову влево")
        case .upLeft: return String(localized: "Подними голову и поверни влево")
        }
    }
}

/// Камера в круге и деления вокруг: записанные зелёные и длиннее, те, куда смотреть сейчас, — светлые.
struct FaceRing: View {
    let scan: FaceScan
    @Environment(\.accessibilityReduceMotion) private var still

    private static let circle: CGFloat = 232
    private static let long: CGFloat = 18
    private static let short: CGFloat = 11
    private static let size = circle + 2 * (long + 9)

    static func tint(_ s: FaceGate.State) -> Color {
        switch s {
        case .open: Palette.success
        case .unsure, .waiting, .closed, .away: Palette.warning
        case .stranger, .photo: Palette.danger
        case .looking: Palette.fillStrong
        }
    }

    var body: some View {
        ZStack {
            CameraPreview(session: scan.camera.session, running: scan.phase == .running)
                .background(Color.black)
                .overlay { if scan.mode == .enroll, scan.phase == .running, scan.way != nil { FaceCross(aim: scan.aim) } }
                .frame(width: Self.circle, height: Self.circle)
                .clipShape(Circle())
            ForEach(scan.lit.indices, id: \.self) { i in tick(i) }
        }
        .frame(width: Self.size, height: Self.size)
    }

    private func tick(_ i: Int) -> some View {
        let test = scan.mode == .test
        let on = test ? scan.gate != .looking : scan.lit[i]
        let next = scan.target.contains(i)
        let height = on ? Self.long : Self.short
        return Capsule()
            .fill(on ? (test ? Self.tint(scan.gate) : Palette.success) : (next ? Palette.textPrimary : Palette.fillStrong))
            .frame(width: 4, height: height)
            // Внутренний край стоит на месте, палочка растёт наружу.
            .offset(y: -(Self.circle / 2 + 8 + height / 2))
            .rotationEffect(.degrees(Double(i) * 360 / Double(FaceEnrollment.ticks)))
            .animation(still ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: on)
            .animation(still ? nil : .easeOut(duration: 0.2), value: next)
    }
}

/// Две дуги, которые гнутся вслед за головой: видно, что поворот замечен.
private struct FaceCross: View {
    var aim: CGPoint

    var body: some View {
        Arcs(x: min(max(aim.x, -1.4), 1.4), y: min(max(aim.y, -1.4), 1.4))
            .stroke(Color(hex: 0xBFE3FF).opacity(0.55), lineWidth: 1.5)
            .animation(.linear(duration: 0.1), value: aim)
    }

    private nonisolated struct Arcs: Shape {
        var x: CGFloat, y: CGFloat
        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { .init(x, y) }
            set { x = newValue.first; y = newValue.second }
        }

        func path(in r: CGRect) -> Path {
            var p = Path()
            let bend = r.width * 0.42
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.midX + x * bend, y: r.midY))
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.midY), control: CGPoint(x: r.midX, y: r.midY - y * bend))
            return p
        }
    }
}

/// Изображение камеры, как в зеркале.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    /// Соединение появляется вместе с камерой: по смене этого значения вид обновится и отзеркалится.
    let running: Bool

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        v.layer = layer
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let c = (v.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = true
    }
}
