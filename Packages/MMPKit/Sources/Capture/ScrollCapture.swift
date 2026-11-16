import AppKit
import Core
import ScreenCaptureKit
import SwiftUI
import VideoToolbox
import os

/// Подсказка о скорости прокрутки (слова автора).
enum ScrollHint: Equatable {
    case smooth, slowDown, slower, resumed

    var text: String {
        switch self {
        case .smooth: "Плавно спускайтесь вниз"
        case .slowDown: "Чуть замедлите прокрутку"
        case .slower: "Медленнее — вернитесь чуть выше, иначе будет пропуск"
        case .resumed: "Пропуск отмечен — дальше плавнее"
        }
    }

    var color: Color {
        switch self {
        case .smooth: ModuleColor.capture.color
        case .slowDown: Palette.warning
        case .slower: Palette.danger
        case .resumed: Palette.warning
        }
    }

    var symbol: String {
        switch self {
        case .smooth: "arrow.down"
        case .slowDown: "tortoise"
        case .slower: "exclamationmark.triangle.fill"
        case .resumed: "scissors"
        }
    }
}

@Observable final class ScrollHUDModel {
    var height = 0
    var preview: CGImage?
    var auto = false
    var gaps = 0
    var autoAvailable = true
    var hint: ScrollHint = .smooth
    @ObservationIgnored var onAuto: () -> Void = {}
    @ObservationIgnored var onDone: () -> Void = {}
    @ObservationIgnored var onCancel: () -> Void = {}
}

/// Снимок с прокруткой: область снимается несколько раз в секунду, кадры сшиваются по мере прокрутки.
/// Прокручивать можно самому или включить автопрокрутку. Return — готово, Esc — отмена.
/// Рамка и панель — окна приложения, в кадр не попадают.
final class ScrollSession {
    private let hub: InputHub
    private let rect: NSRect
    private let screen: NSScreen
    private let stitcher = Stitcher()
    private let queue = DispatchQueue(label: "mmp.scroll-stitch", qos: .userInitiated)
    private let model = ScrollHUDModel()
    private var panels: [NSPanel] = []
    private var keyToken: InputHandlerToken?
    private var running = true
    private var autoTimer: Timer?
    private var lastGrowth = Date()
    private var hintSince = Date()
    private var lastPreview = Date.distantPast
    private var stream: RegionStream?
    /// Окно под областью — ему шлём прокрутку (не трогая курсор и окно под ним).
    private let target: (id: CGWindowID, pid: pid_t)?
    private let log: Logger
    var onFinish: (CGImage?, NSRect, NSScreen) -> Void = { _, _, _ in }

    init(hub: InputHub, rect: NSRect, screen: NSScreen, log: Logger) {
        self.hub = hub
        self.rect = rect
        self.screen = screen
        self.log = log
        target = SelectionSession.window(at: NSPoint(x: rect.midX, y: rect.midY))
            .flatMap { hit in Self.pid(of: hit.id).map { (hit.id, $0) } }
    }

    private static func pid(of id: CGWindowID) -> pid_t? {
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        return info?.first?[kCGWindowOwnerPID as String] as? pid_t
    }

    func start() {
        model.autoAvailable = target != nil
        model.onAuto = { [weak self] in self?.toggleAuto() }
        model.onDone = { [weak self] in self?.finish(cancel: false) }
        model.onCancel = { [weak self] in self?.finish(cancel: true) }
        showBorder()
        showHUD()
        keyToken = hub.register(owner: "capture.scroll", priority: 400, events: [.keyDown]) { [weak self] _, event in
            guard let self, self.running else { return .pass }
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 53: DispatchQueue.main.async { self.finish(cancel: true) }; return .swallow
            case 36, 76: DispatchQueue.main.async { self.finish(cancel: false) }; return .swallow
            default: return .pass
            }
        }
        // Непрерывный поток кадров (до 30 в секунду, только когда картинка меняется): прокручивать можно
        // заметно быстрее, чем при отдельных снимках. Не вышло — запасной путь отдельными снимками.
        let s = stitcher
        let st = RegionStream(queue: queue) { [weak self] img in
            let t0 = Date()
            let r = s.add(img)
            let now = Date()
            self?.timing.add(now.timeIntervalSince(t0))
            var preview: CGImage?
            if r != .same, r != .up, r != .lost, now.timeIntervalSince(self?.previewStamp.value ?? .distantPast) > 0.15 {
                preview = s.preview(width: 300)
                self?.previewStamp.value = now
            }
            let box = (r, preview.map(UncheckedImage.init), s.height, s.gaps, s.full)
            let sendable = UncheckedResult(box)
            DispatchQueue.main.async { self?.apply(sendable.value) }
        }
        stream = st
        Task { @MainActor in
            do {
                try await st.start(rect: rect, screen: screen)
            } catch {
                log.error("Поток кадров не запустился: \(error.localizedDescription, privacy: .public) — снимаю отдельными кадрами")
                stream = nil
                await loop()
            }
        }
        Task { @MainActor in await watchdog() }
    }

    /// Сколько уходит на сшивку кадра (для лога).
    private let timing = TimingBox()

    /// Время последнего превью — читается из очереди сшивки.
    private let previewStamp = StampBox()

    private var tally: [String: Int] = [:]

    private func apply(_ r: (Stitcher.Result, UncheckedImage?, Int, Int, Bool)) {
        guard running else { return }
        let key: String = switch r.0 {
        case .grew: "вырос"; case .same: "тот же"; case .up: "вверх"; case .lost: "потерян"; case .resumed: "с пропуском"
        }
        tally[key, default: 0] += 1
        let now = Date()
        switch r.0 {
        case let .grew(_, share):
            lastGrowth = now
            if let p = r.1 { model.preview = p.image }
            model.height = r.2
            if share > 0.5 {
                setHint(.slowDown)
            } else if model.hint == .slower || now.timeIntervalSince(hintSince) > 1.5 {
                setHint(.smooth)
            }
        case .lost:
            setHint(.slower)
        case .resumed:
            lastGrowth = now
            if let p = r.1 { model.preview = p.image }
            model.height = r.2
            setHint(.resumed)
        case .same, .up:
            if model.hint == .slowDown || model.hint == .resumed, now.timeIntervalSince(hintSince) > 1.5 { setHint(.smooth) }
        }
        model.gaps = r.3
        if r.4 { finish(cancel: false) }
    }

    private func setHint(_ h: ScrollHint) {
        if model.hint != h {
            log.info("Прокрутка: подсказка \(h.text, privacy: .public)")
            withAnimation(.easeOut(duration: 0.15)) { model.hint = h }
        }
        hintSince = Date()
    }

    /// Автопрокрутка дошла до конца — останавливаем её (снимок остаётся открытым).
    private func watchdog() async {
        while running {
            if model.auto, Date().timeIntervalSince(lastGrowth) > 1.4 { toggleAuto() }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Запасной путь: отдельные снимки, следующий — только после сшивки прошлого.
    private func loop() async {
        while running {
            if let img = try? await Grabber.region(rect, on: screen) {
                let s = stitcher, box = UncheckedImage(img)
                let result: UncheckedResult = await withCheckedContinuation { cont in
                    queue.async {
                        let r = s.add(box.image)
                        let p: CGImage? = (r != .same && r != .up && r != .lost) ? s.preview(width: 300) : nil
                        cont.resume(returning: UncheckedResult((r, p.map(UncheckedImage.init), s.height, s.gaps, s.full)))
                    }
                }
                apply(result.value)
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func toggleAuto() {
        model.auto.toggle()
        autoTimer?.invalidate()
        autoTimer = nil
        guard model.auto, let target else { return }
        lastGrowth = Date()
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: rect.midX, y: primary - rect.midY)
        autoTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -26, wheel2: 0, wheel3: 0) else { return }
            e.location = point
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.id))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.id))
            e.setIntegerValueField(.eventSourceUserData, value: InputHub.syntheticMark)
            // Отправка прямо процессу приходит без номера окна, и прокрутка её не принимает (проверено):
            // шлём в сеанс с координатой центра области.
            e.post(tap: .cgSessionEventTap)
        }
    }

    func finish(cancel: Bool) {
        guard running else { return }
        running = false
        log.info("Прокрутка: кадров \(self.stream?.received ?? -1), готовых \(self.stream?.complete ?? -1), итоги \(self.tally, privacy: .public), сшивка кадра в среднем \(Int(self.timing.average * 1000)) мс, макс \(Int(self.timing.max * 1000)) мс")
        stream?.stop()
        stream = nil
        autoTimer?.invalidate()
        autoTimer = nil
        if let keyToken { hub.unregister(keyToken) }
        keyToken = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        guard !cancel else { onFinish(nil, rect, screen); return }
        let s = stitcher
        queue.async { [weak self] in
            let img = s.compose().map(UncheckedImage.init)
            DispatchQueue.main.async {
                guard let self else { return }
                self.log.info("Снимок с прокруткой: \(img?.image.height ?? 0) пикс, пропусков \(s.gaps)")
                self.onFinish(img?.image, self.rect, self.screen)
            }
        }
    }

    // MARK: Окна

    private func panel(_ frame: NSRect, mouse: Bool) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = !mouse
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panels.append(p)
        return p
    }

    private func showBorder() {
        let p = panel(rect.insetBy(dx: -4, dy: -4), mouse: false)
        let host = NSHostingView(rootView: ScrollBorder(model: model))
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(rect.insetBy(dx: -4, dy: -4), display: true)
        p.orderFrontRegardless()
    }

    private func showHUD() {
        let v = screen.visibleFrame
        let size = NSSize(width: 200, height: min(max(rect.height, 280), 480))
        var x = rect.maxX + 14
        if x + size.width > v.maxX { x = rect.minX - 14 - size.width }
        if x < v.minX { x = rect.maxX - size.width - 12 }
        let y = min(max(rect.maxY - size.height, v.minY + 8), v.maxY - size.height)
        let p = panel(NSRect(x: x, y: y, width: size.width, height: size.height), mouse: true)
        let host = NSHostingView(rootView: ScrollHUD(model: model))
        host.sizingOptions = []
        p.contentView = host
        p.hasShadow = true
        p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        p.orderFrontRegardless()
    }

    var debugHeight: Int { model.height }
    func debugAuto() { if !model.auto { toggleAuto() } }
}

struct ScrollBorder: View {
    let model: ScrollHUDModel

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(model.hint.color, style: StrokeStyle(lineWidth: model.hint == .smooth ? 2.5 : 3.5, dash: [8, 5]))
            .shadow(color: .black.opacity(0.4), radius: 3)
            .padding(1)
    }
}

/// Панель снимка с прокруткой: растущее превью, высота, автопрокрутка, «Готово», «Отмена».
struct ScrollHUD: View {
    let model: ScrollHUDModel

    var body: some View {
        let tint = ModuleColor.capture.color
        VStack(spacing: Spacing.s) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: model.hint.symbol).font(.system(size: 12, weight: .bold))
                Text(model.hint.text).font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(model.hint == .smooth ? Palette.textPrimary : model.hint.color)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(model.hint.color.opacity(model.hint == .smooth ? 0.12 : 0.2)))
            .contentTransition(.opacity)
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.35)
                    if let p = model.preview {
                        // На всю ширину, видно низ — последнее, что пришито.
                        let h = g.size.width * CGFloat(p.height) / CGFloat(max(p.width, 1))
                        Image(decorative: p, scale: 1).resizable()
                            .frame(width: g.size.width, height: h)
                    }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text("\(model.height.formatted()) пикс")
                .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            if model.autoAvailable {
                Button(action: model.onAuto) {
                    Label(model.auto ? "Стоп" : "Автопрокрутка", systemImage: model.auto ? "pause.fill" : "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button(action: model.onCancel) { Text("Отмена").frame(maxWidth: .infinity) }.buttonStyle(.secondary)
                Button(action: model.onDone) { Text("Готово").frame(maxWidth: .infinity) }.buttonStyle(.primary)
            }
        }
        .padding(Spacing.m)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panelSolid.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

nonisolated final class StampBox: @unchecked Sendable {
    var value = Date.distantPast
}

nonisolated struct UncheckedResult: @unchecked Sendable {
    let value: (Stitcher.Result, UncheckedImage?, Int, Int, Bool)
    init(_ v: (Stitcher.Result, UncheckedImage?, Int, Int, Bool)) { value = v }
}

/// Непрерывный поток кадров области (ScreenCaptureKit). Кадры приходят, только когда картинка меняется.
nonisolated final class RegionStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue: DispatchQueue
    private let onFrame: (CGImage) -> Void
    /// Самопроверка: сколько кадров пришло и сколько со статусом «готов».
    private(set) var received = 0
    private(set) var complete = 0

    init(queue: DispatchQueue, onFrame: @escaping (CGImage) -> Void) {
        self.queue = queue
        self.onFrame = onFrame
    }

    @MainActor func start(rect: NSRect, screen: NSScreen) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = screen.displayID
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Grabber.Failure(message: "Экран не найден") }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        cfg.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        cfg.width = Int(rect.width * scale)
        cfg.height = Int(rect.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = false
        cfg.queueDepth = 5
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.captureResolution = .best
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        s.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        received += 1
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer else { return }
        complete += 1
        // Своя копия пикселей: картинка из VideoToolbox ссылается на буфер потока, а кадры держатся для сшивки —
        // буферы кончались, поток переставал присылать новое, а удержанные кадры перезаписывались.
        var cg: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg)
        guard let cg, let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        if let copy = ctx.makeImage() { onFrame(copy) }
    }
}

nonisolated final class TimingBox: @unchecked Sendable {
    private var total: Double = 0, count = 0
    private(set) var max: Double = 0
    func add(_ t: Double) { total += t; count += 1; if t > max { max = t } }
    var average: Double { count > 0 ? total / Double(count) : 0 }
}
