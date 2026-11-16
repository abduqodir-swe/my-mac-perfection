import AppKit
import Core
import SwiftUI
import os

@Observable final class ScrollHUDModel {
    var height = 0
    var preview: CGImage?
    var auto = false
    var gaps = 0
    var autoAvailable = true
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
        Task { @MainActor in await loop() }
    }

    /// Снимать, пока сеанс идёт: следующий кадр — только после сшивки прошлого.
    private func loop() async {
        while running {
            if let img = try? await Grabber.region(rect, on: screen) {
                let s = stitcher, box = UncheckedImage(img)
                let result: (Bool, CGImage?, Int, Int, Bool) = await withCheckedContinuation { cont in
                    queue.async {
                        let grew = s.add(box.image)
                        let p = grew ? s.preview(width: 300) : nil
                        cont.resume(returning: (grew, p, s.height, s.gaps, s.full))
                    }
                }
                if result.0 {
                    lastGrowth = Date()
                    model.preview = result.1
                    model.height = result.2
                }
                model.gaps = result.3
                if result.4 { finish(cancel: false); return }
            }
            // Автопрокрутка дошла до конца — останавливаем её (снимок остаётся открытым).
            if model.auto, Date().timeIntervalSince(lastGrowth) > 1.4 { toggleAuto() }
            try? await Task.sleep(for: .milliseconds(70))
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
        let host = NSHostingView(rootView: ScrollBorder())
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
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(ModuleColor.capture.color, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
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
            Text(model.height > 0 ? "\(model.height.formatted()) пикс" : "Прокручивай")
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
