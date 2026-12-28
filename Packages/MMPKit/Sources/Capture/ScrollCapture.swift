import AppKit
import Core
import ScreenCaptureKit
import SwiftUI
import VideoToolbox
import os

/// Подсказка в панели снимка с прокруткой (слова автора; «не сшивается» и «уже снято» — предложения аудита).
enum ScrollHint: Equatable {
    case smooth, slowDown, slower, resumed, noMatch, behind

    var text: String {
        switch self {
        case .smooth: String(localized: "Прокручивай вниз плавно")
        case .slowDown: String(localized: "Чуть медленнее")
        case .slower: String(localized: "Слишком быстро, вернись чуть выше")
        case .resumed: String(localized: "Пропуск отмечен, дальше плавнее")
        case .noMatch: String(localized: "Не сшивается: выдели только ленту без поля ввода")
        case .behind: String(localized: "Это место уже снято, прокрути ниже")
        }
    }

    var color: Color {
        switch self {
        case .smooth: ModuleColor.capture.color
        case .slowDown, .resumed, .behind: Palette.warning
        case .slower, .noMatch: Palette.danger
        }
    }

    var symbol: String {
        switch self {
        case .smooth: "arrow.down"
        case .slowDown: "tortoise"
        case .slower, .noMatch: "exclamationmark.triangle.fill"
        case .resumed: "scissors"
        case .behind: "arrow.down.to.line"
        }
    }

    /// Красная рамка — тревога.
    var alarming: Bool { self == .slower || self == .noMatch }
}

@Observable final class ScrollHUDModel {
    nonisolated deinit {}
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

/// Снимок с прокруткой: область снимается потоком до 30 кадров в секунду, кадры сшиваются по мере прокрутки.
/// Прокручивать можно самому или включить автопрокрутку. Return — готово, Esc — отмена.
/// Рамка и панель — окна приложения, в кадр не попадают.
final class ScrollSession {
    nonisolated deinit {}
    private let hub: InputHub
    private let rect: NSRect
    private let screen: NSScreen
    private let stitcher = Stitcher()
    private let queue = DispatchQueue(label: "mmp.scroll-stitch", qos: .userInitiated)
    private let model = ScrollHUDModel()
    private var panels: [NSPanel] = []
    private var keyToken: InputHandlerToken?
    private(set) var running = true
    private var autoTimer: Timer?
    private var lastGrowth = Date()
    private var hintSince = Date()
    private var lostSince: Date?
    private var resumesWithoutGrowth = 0
    private var stream: RegionStream?
    private var loopFailures = 0
    /// Окно под областью — ему шлём прокрутку (не трогая курсор и окно под ним).
    private let target: (id: CGWindowID, pid: pid_t)?
    private let log: Logger
    /// Снимок упёрся в предел высоты — после выдачи скажем об этом.
    private(set) var hitLimit = false
    /// Закончен отменой (Esc, «Отмена»): пустой итог — не ошибка.
    private(set) var cancelled = false
    /// Поток оборвался, и об этом уже сказано (`onBroken`).
    private(set) var broken = false
    /// Самопроверка: готовый снимок — в этот файл, а не в буфер (только для текущего сеанса).
    var debugOutput: String?
    var onFinish: (CGImage?, NSRect, NSScreen) -> Void = { _, _, _ in }
    /// Поток кадров оборвался (запись экрана отозвана, экран отключён).
    var onBroken: (String) -> Void = { _ in }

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
        // Непрерывный поток кадров (до 30 в секунду, только когда картинка меняется). Не вышло — отдельные снимки.
        let s = stitcher, timing = self.timing, stamp = self.previewStamp
        let st = RegionStream(queue: queue) { [weak self] img in
            let t0 = Date()
            let r = s.add(img)
            let now = Date()
            timing.add(now.timeIntervalSince(t0))
            let p = Self.previewIfNeeded(r, s, stamp, now)
            let out = UncheckedResult((r, p.map(UncheckedImage.init), s.height, s.gaps, s.full))
            DispatchQueue.main.async { self?.apply(out.value) }
        }
        st.onStop = { [weak self] reason in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                self.log.error("Поток кадров оборвался: \(reason, privacy: .public)")
                self.broken = true
                self.onBroken(String(localized: "Запись экрана прервалась"))
                self.finish(cancel: false)
            }
        }
        stream = st
        Task { @MainActor in
            do {
                try await st.start(rect: rect, screen: screen)
                if !running { st.stop() }
            } catch {
                guard running else { return }
                log.error("Поток кадров не запустился: \(error.localizedDescription, privacy: .public) — снимаю отдельными кадрами")
                stream = nil
                await loop()
            }
        }
        Task { @MainActor in await watchdog() }
    }

    nonisolated private static func previewIfNeeded(_ r: Stitcher.Result, _ s: Stitcher, _ stamp: StampBox, _ now: Date) -> CGImage? {
        switch r {
        case .grew, .resumed:
            guard now.timeIntervalSince(stamp.value) > 0.15 else { return nil }
            stamp.value = now
            return s.preview(width: 300)
        default: return nil
        }
    }

    /// Сколько уходит на сшивку кадра (для лога).
    private let timing = TimingBox()
    /// Время последнего превью — читается из очереди сшивки.
    private let previewStamp = StampBox()
    private var tally: [String: Int] = [:]

    private func apply(_ r: (Stitcher.Result, UncheckedImage?, Int, Int, Bool)) {
        guard running else { return }
        let key: String = switch r.0 {
        case .grew: "вырос"; case .same: "тот же"; case .behind: "в снятом"; case .lost: "потерян"; case .resumed: "с пропуском"
        }
        tally[key, default: 0] += 1
        let now = Date()
        if case .lost = r.0 { if lostSince == nil { lostSince = now } } else { lostSince = nil }
        switch r.0 {
        case let .grew(_, share):
            lastGrowth = now
            resumesWithoutGrowth = 0
            if let p = r.1 { model.preview = p.image }
            model.height = r.2
            if share > 0.5, !model.auto {
                setHint(.slowDown)
            } else if model.hint != .slowDown || now.timeIntervalSince(hintSince) > 1.5 {
                setHint(.smooth)
            }
        case let .lost(reason):
            // Красное — только если потеря держится дольше 0,3 с: одиночный сбойный кадр не пугает.
            guard let since = lostSince, now.timeIntervalSince(since) >= 0.3 else { break }
            if model.auto { break }  // при автопрокрутке вернуться руками нельзя — не просим
            setHint(reason == .tooFast ? .slower : .noMatch)
        case .resumed:
            lastGrowth = now
            if let p = r.1 { model.preview = p.image }
            model.height = r.2
            resumesWithoutGrowth += 1
            if model.auto {
                // Два разрыва подряд без роста — сшивать не выходит: останавливаем автопрокрутку.
                if resumesWithoutGrowth >= 2 { toggleAuto(); setHint(.noMatch) }
            } else {
                setHint(.resumed)
            }
        case .behind:
            if now.timeIntervalSince(lastGrowth) > 1.5 { setHint(.behind) }
        case .same:
            if model.hint != .smooth, model.hint != .noMatch || lostSince == nil, now.timeIntervalSince(hintSince) > 1.5 {
                setHint(.smooth)
            }
        }
        model.gaps = r.3
        if r.4 { hitLimit = true; finish(cancel: false) }
    }

    private func setHint(_ h: ScrollHint) {
        if model.hint != h {
            log.info("Прокрутка: подсказка \(h.text, privacy: .public)")
            withAnimation(.easeOut(duration: 0.15)) { model.hint = h }
        }
        hintSince = Date()
    }

    /// Раз в 0,2 с: отметить висящий пропуск (кадры не идут, когда страница стоит) и остановить
    /// автопрокрутку, дошедшую до конца (но не пока кадр потерян — тогда «роста нет» по другой причине).
    private func watchdog() async {
        while running {
            let s = stitcher
            let r: UncheckedResult? = await withCheckedContinuation { cont in
                queue.async {
                    let t = s.tick()
                    cont.resume(returning: t.map { UncheckedResult(($0, s.preview(width: 300).map(UncheckedImage.init), s.height, s.gaps, s.full)) })
                }
            }
            if let r { apply(r.value) }
            if model.auto, lostSince == nil, Date().timeIntervalSince(lastGrowth) > 1.4 { toggleAuto() }
            // Служебные окна, появившиеся после старта (тост, карточка снимка), — тоже вон из потока.
            if running { await stream?.refreshExclusions() }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Запасной путь: отдельные снимки, следующий — только после сшивки прошлого. 10 неудач подряд — сдаёмся.
    private func loop() async {
        while running {
            if let img = try? await Grabber.region(rect, on: screen) {
                loopFailures = 0
                let s = stitcher, box = UncheckedImage(img), stamp = previewStamp
                let result: UncheckedResult = await withCheckedContinuation { cont in
                    queue.async {
                        let r = s.add(box.image)
                        let p = Self.previewIfNeeded(r, s, stamp, Date())
                        cont.resume(returning: UncheckedResult((r, p.map(UncheckedImage.init), s.height, s.gaps, s.full)))
                    }
                }
                apply(result.value)
            } else {
                loopFailures += 1
                if loopFailures >= 10 {
                    broken = true
                    onBroken(String(localized: "Не удаётся снять область"))
                    finish(cancel: false)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func toggleAuto() {
        guard running else { return }
        if !model.auto {
            // Автопрокрутка шлёт события прокрутки — без разрешения система молча их выбросит.
            guard CGPreflightPostEventAccess() else {
                CGRequestPostEventAccess()
                Toasts.shared.show(String(localized: "Для автопрокрутки нужен «Универсальный доступ»"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
                return
            }
        }
        model.auto.toggle()
        autoTimer?.invalidate()
        autoTimer = nil
        let step = Int(26 * screen.backingScaleFactor)
        let s = stitcher
        queue.async { [auto = model.auto] in s.autoStep = auto ? step : 0 }
        resumesWithoutGrowth = 0
        guard model.auto, let target else { return }
        lastGrowth = Date()
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: rect.midX, y: primary - rect.midY)
        let mark = InputHub.syntheticMark
        autoTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -26, wheel2: 0, wheel3: 0) else { return }
            e.location = point
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.id))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.id))
            e.setIntegerValueField(.eventSourceUserData, value: mark)
            // Отправка прямо процессу приходит без номера окна, и прокрутка её не принимает (проверено):
            // шлём в сеанс с координатой центра области.
            e.post(tap: .cgSessionEventTap)
        }
    }

    func finish(cancel: Bool) {
        guard running else { return }
        running = false
        cancelled = cancel
        let st = stream
        stream = nil
        st?.stop()
        autoTimer?.invalidate()
        autoTimer = nil
        if let keyToken { hub.unregister(keyToken) }
        keyToken = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        let s = stitcher, timing = self.timing, tally = self.tally, log = self.log
        // Замыкание и экран живут на главном потоке — в очередь сшивки едут в коробке и обратно.
        let back = UncheckedBox((onFinish, rect, screen))
        // Счётчики пишутся очередью сшивки — читаем их там же.
        queue.async {
            log.info("Прокрутка: кадров \(st?.received ?? -1), готовых \(st?.complete ?? -1), итоги \(tally, privacy: .public), сшивка кадра в среднем \(Int(timing.average * 1000)) мс, макс \(Int(timing.max * 1000)) мс")
            let img = cancel ? nil : s.compose().map(UncheckedImage.init)
            let gaps = s.gaps
            DispatchQueue.main.async {
                if !cancel { log.info("Снимок с прокруткой: \(img?.image.height ?? 0) пикс, пропусков \(gaps)") }
                // Без разбора кортежа: на нём компилятор Swift 6.4 падает (ошибка владения в SILGen).
                let box = back.value
                box.0(img?.image, box.1, box.2)
            }
        }
    }

    // MARK: Окна

    private func panel(_ frame: NSRect, mouse: Bool) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        CaptureExclusion.add(p)
        p.appearance = PanelStyle.appearance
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

    /// Панель — сбоку от области; нет места сбоку — снизу или сверху (пониже); нигде — внутри, у края.
    private func showHUD() {
        let v = screen.visibleFrame
        var size = NSSize(width: 200, height: min(max(rect.height, 280), 480))
        var origin: NSPoint
        if rect.maxX + 14 + size.width <= v.maxX {
            origin = NSPoint(x: rect.maxX + 14, y: rect.maxY - size.height)
        } else if rect.minX - 14 - size.width >= v.minX {
            origin = NSPoint(x: rect.minX - 14 - size.width, y: rect.maxY - size.height)
        } else if rect.minY - 14 - 280 >= v.minY {
            size.height = min(rect.minY - 14 - v.minY, 360)
            origin = NSPoint(x: rect.maxX - size.width, y: rect.minY - 14 - size.height)
        } else if rect.maxY + 14 + 280 <= v.maxY {
            size.height = min(v.maxY - rect.maxY - 14, 360)
            origin = NSPoint(x: rect.maxX - size.width, y: rect.maxY + 14)
        } else {
            origin = NSPoint(x: rect.maxX - size.width - 12, y: rect.maxY - size.height - 12)
        }
        origin.x = min(max(origin.x, v.minX + 8), v.maxX - size.width - 8)
        origin.y = min(max(origin.y, v.minY + 8), v.maxY - size.height)
        let frame = NSRect(origin: origin, size: size)
        let p = panel(frame, mouse: true)
        let host = NSHostingView(rootView: ScrollHUD(model: model))
        host.sizingOptions = []
        p.contentView = host
        p.hasShadow = true
        p.setFrame(frame, display: true)
        p.orderFrontRegardless()
    }

    var debugHeight: Int { model.height }
    func debugAuto() { if !model.auto { toggleAuto() } }
}

struct ScrollBorder: View {
    let model: ScrollHUDModel

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(model.hint.color, style: StrokeStyle(lineWidth: model.hint.alarming ? 3.5 : 2.5, dash: [8, 5]))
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
                    Label(model.auto ? String(localized: "Стоп") : String(localized: "Автопрокрутка"), systemImage: model.auto ? "pause.fill" : "arrow.down.circle")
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
        .panelLook()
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
    /// Поток остановился сам (не нашими руками): причина.
    var onStop: (String) -> Void = { _ in }
    /// Остановлен нами — в том числе до того, как успел запуститься.
    private var cancelled = false
    /// Самопроверка: сколько кадров пришло и сколько со статусом «готов».
    private(set) var received = 0
    private(set) var complete = 0
    /// Экран потока и служебные окна, уже учтённые в его фильтре (главный поток).
    private var display: SCDisplay?
    private var excluded: Set<CGWindowID> = []

    init(queue: DispatchQueue, onFrame: @escaping (CGImage) -> Void) {
        self.queue = queue
        self.onFrame = onFrame
    }

    @MainActor func start(rect: NSRect, screen: NSScreen) async throws {
        // Со скрытыми окнами: служебное окно, что сейчас не на экране (тост), исключается заранее.
        let ids = Self.shownExclusions
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        if cancelled { return }
        let id = screen.displayID
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Grabber.Failure(message: String(localized: "Экран не найден")) }
        self.display = display
        excluded = ids
        let filter = SCContentFilter(display: display, excludingWindows: Grabber.excludedWindows(in: content))
        let cfg = SCStreamConfiguration()
        // Область — по пикселям экрана: иначе ScreenCaptureKit пересэмплирует, и текст мылится.
        let geo = Grabber.sourceGeometry(for: rect, on: screen)
        guard geo.sourceRect.width > 0, geo.sourceRect.height > 0 else { throw Grabber.Failure(message: String(localized: "Область вне экрана")) }
        cfg.preservesAspectRatio = false
        cfg.sourceRect = geo.sourceRect
        cfg.width = geo.width
        cfg.height = geo.height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = false
        cfg.queueDepth = 5
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.captureResolution = .best
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
        if cancelled { stop() }
    }

    /// Появились новые служебные окна снимка — обновить фильтр потока, чтобы они не вшились в кадр.
    @MainActor func refreshExclusions() async {
        let ids = Self.shownExclusions
        guard !ids.isSubset(of: excluded), stream != nil, let display else { return }
        // Помечаем сразу: окно, которого нет в списке системы, не дёргает обновление каждый оборот.
        excluded.formUnion(ids)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              !cancelled, let s = stream else { return }
        let filter = SCContentFilter(display: display, excludingWindows: Grabber.excludedWindows(in: content))
        s.updateContentFilter(filter) { _ in }
    }

    /// Служебные окна снимка, что сейчас на экране: появилось новое — фильтр обновляется.
    @MainActor private static var shownExclusions: Set<CGWindowID> {
        CaptureExclusion.windowNumbers.filter { NSApp.window(withWindowNumber: Int($0))?.isVisible == true }
    }

    func stop() {
        cancelled = true
        guard let s = stream else { return }
        stream = nil
        try? s.removeStreamOutput(self, type: .screen)
        s.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard !cancelled else { return }
        self.stream = nil
        onStop(error.localizedDescription)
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

nonisolated struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}
