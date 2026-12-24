import AVFoundation
import Core
import SwiftUI

/// Окно камеры: круг с изображением, кольцо хода записи или ответа, одна фраза под ним.
struct FacePanel: View {
    let scan: FaceScan
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    private static let circle: CGFloat = 220

    var body: some View {
        VStack(spacing: Spacing.l) {
            ZStack {
                CameraPreview(session: scan.camera.session)
                    .frame(width: Self.circle, height: Self.circle)
                    .background(Color.black)
                    .clipShape(Circle())
                ring
            }
            .frame(width: Self.circle + 28, height: Self.circle + 28)
            .accessibilityHidden(true)

            VStack(spacing: Spacing.xs) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                Text(detail).font(Typo.body).foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 62, alignment: .top)
            .accessibilityElement(children: .combine)

            if scan.mode == .test, scan.phase == .running { level }

            HStack {
                Spacer()
                if scan.phase == .finished || scan.mode == .test {
                    Button("Готово") { close() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                } else {
                    Button("Отмена") { close() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(Spacing.xxl)
        .frame(width: 380)
        .background(Palette.window)
        .task { await scan.start() }
        .onDisappear { scan.stop() }
    }

    // MARK: Кольцо

    private var ring: some View {
        ZStack {
            Circle().stroke(Palette.fillStrong, lineWidth: 6)
            Circle()
                .trim(from: 0, to: scan.mode == .enroll ? scan.progress : (scan.answer == .looking ? 0 : 1))
                .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(3)
        .animation(still ? nil : .easeOut(duration: 0.25), value: scan.progress)
        .animation(still ? nil : .easeOut(duration: 0.25), value: scan.answer)
    }

    private var tint: Color {
        guard scan.mode == .test else { return scan.phase == .finished ? Palette.success : Palette.accent }
        switch scan.answer {
        case .you: return Palette.success
        case .unsure: return Palette.warning
        case .stranger: return Palette.danger
        case .looking: return Palette.accent
        }
    }

    /// Сходство числом и отметка порога: видно, с каким запасом узнаёт.
    private var level: some View {
        VStack(spacing: Spacing.xs) {
            GeometryReader { g in
                Meter(Double(scan.score), tint: tint)
                Rectangle().fill(Palette.textPrimary).frame(width: 2, height: 11)
                    .offset(x: g.size.width * Double(FaceMatcher.threshold) - 1, y: -3)
            }
            .frame(height: 5)
            Text("Сходство \(Int((max(scan.score, 0) * 100).rounded())) из 100, нужно \(Int(FaceMatcher.threshold * 100))")
                .font(Typo.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, Spacing.l)
    }

    // MARK: Слова

    private var title: String {
        switch scan.phase {
        case .starting: return String(localized: "Включаю камеру")
        case .failed: return String(localized: "Не получилось")
        case .finished: return String(localized: "Лицо записано")
        case .running: break
        }
        if scan.mode == .test {
            switch scan.answer {
            case .looking: return String(localized: "Посмотри в камеру")
            case .you: return String(localized: "Это ты")
            case .unsure: return String(localized: "Не уверен")
            case .stranger: return String(localized: "Не ты")
            }
        }
        switch scan.step {
        case .front: return String(localized: "Посмотри прямо в камеру")
        case .side: return String(localized: "Немного поверни голову вбок")
        case .otherSide: return String(localized: "Теперь в другую сторону")
        case .tilt: return String(localized: "Слегка подними или опусти голову")
        }
    }

    private var detail: String {
        switch scan.phase {
        case .starting: return ""
        case .failed(let why): return why
        case .finished: return String(localized: "Теперь проверь, узнаёт ли тебя приложение.")
        case .running: break
        }
        if scan.mode == .test {
            if scan.faces == 0 { return String(localized: "Лица не видно") }
            if scan.faces > 1 { return String(localized: "В кадре несколько лиц") }
            return scan.matched ?? ""
        }
        switch scan.hint {
        case .ok: return String(localized: "Так, держи")
        case .noFace: return String(localized: "Лица не видно")
        case .manyFaces: return String(localized: "В кадре несколько лиц, нужен ты один")
        case .closer: return String(localized: "Сядь ближе")
        case .dark: return String(localized: "Плохо видно: добавь света и не двигайся")
        case .straight: return String(localized: "Держи голову ровно")
        case .turnMore: return String(localized: "Ещё чуть-чуть")
        case .turnLess: return String(localized: "Слишком сильно, поверни обратно")
        case .otherWay: return String(localized: "Эта сторона уже есть, нужна другая")
        case .tiltMore: return String(localized: "Ещё чуть-чуть")
        case .tiltLess: return String(localized: "Слишком сильно, вернись немного")
        case .stranger: return String(localized: "Похоже, это другой человек")
        }
    }
}

/// Изображение камеры, как в зеркале.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        v.layer = layer
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        // Соединение появляется вместе с камерой, поэтому зеркалим при каждом обновлении.
        guard let c = (v.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = true
    }
}
