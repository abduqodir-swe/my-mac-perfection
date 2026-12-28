import AppKit
import Core

nonisolated enum Ruler {
    /// Насколько может отличаться канал цвета, чтобы пиксель считался тем же цветом (сглаживание, шум).
    static let tolerance: Int32 = 14

    /// 160 → «160», 160.5 → «160,5».
    static func num(_ v: CGFloat) -> String {
        let r = (v * 10).rounded() / 10
        if r == r.rounded() { return String(Int(r)) }
        return String(format: "%.1f", r).replacingOccurrences(of: ".", with: decimalSeparator)
    }

    /// Запятая в русском интерфейсе, точка в остальных (Ruler вне главного потока — без AppLocale).
    static let decimalSeparator = (Bundle.main.preferredLocalizations.first ?? "ru").hasPrefix("ru") ? "," : "."
}

/// Кадр экрана таблицей пикселей (BGRA, строки сверху вниз) — для поиска краёв.
nonisolated final class PixelMap: @unchecked Sendable {
    let width: Int
    let height: Int
    private let px: [UInt32]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt32](repeating: 0, count: w * h)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        width = w
        height = h
        px = buf
    }

    @inline(__always) private static func near(_ a: UInt32, _ b: UInt32, _ tol: Int32) -> Bool {
        if a == b { return true }
        let d0 = abs(Int32(a & 0xFF) - Int32(b & 0xFF))
        let d1 = abs(Int32((a >> 8) & 0xFF) - Int32((b >> 8) & 0xFF))
        let d2 = abs(Int32((a >> 16) & 0xFF) - Int32((b >> 16) & 0xFF))
        return max(d0, d1, d2) <= tol
    }

    /// Одноцветный отрезок через пиксель (x, y) по горизонтали и по вертикали; крайние пиксели — включительно.
    func span(x: Int, y: Int, tol: Int32 = Ruler.tolerance) -> (x0: Int, x1: Int, y0: Int, y1: Int) {
        let x = min(max(x, 0), width - 1), y = min(max(y, 0), height - 1), w = width, h = height
        return px.withUnsafeBufferPointer { p in
            let c = p[y * w + x]
            var x0 = x, x1 = x, y0 = y, y1 = y
            while x0 > 0, Self.near(p[y * w + x0 - 1], c, tol) { x0 -= 1 }
            while x1 < w - 1, Self.near(p[y * w + x1 + 1], c, tol) { x1 += 1 }
            while y0 > 0, Self.near(p[(y0 - 1) * w + x], c, tol) { y0 -= 1 }
            while y1 < h - 1, Self.near(p[(y1 + 1) * w + x], c, tol) { y1 += 1 }
            return (x0, x1, y0, y1)
        }
    }

    /// Рамка, поджатая к содержимому: каждый край идёт внутрь, пока вся его линия — цвета фона (цвет угла рамки).
    /// Внутри один фон — nil. Границы включительно.
    func trim(x0: Int, y0: Int, x1: Int, y1: Int, tol: Int32 = Ruler.tolerance) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        var a = max(0, min(x0, x1)), b = min(width - 1, max(x0, x1))
        var t = max(0, min(y0, y1)), d = min(height - 1, max(y0, y1))
        guard a <= b, t <= d else { return nil }
        let w = width
        return px.withUnsafeBufferPointer { p -> (Int, Int, Int, Int)? in
            let bg = p[t * w + a]
            func rowEmpty(_ y: Int) -> Bool {
                for x in a...b where !Self.near(p[y * w + x], bg, tol) { return false }
                return true
            }
            func colEmpty(_ x: Int) -> Bool {
                for y in t...d where !Self.near(p[y * w + x], bg, tol) { return false }
                return true
            }
            while t <= d, rowEmpty(t) { t += 1 }
            guard t <= d else { return nil }
            while rowEmpty(d) { d -= 1 }
            while colEmpty(a) { a += 1 }
            while colEmpty(b) { b -= 1 }
            return (a, t, b, d)
        }
    }
}

/// Замер в координатах подложки (pt, начало сверху слева).
enum Measure {
    /// Перекрестие от точки до краёв: точка и протяжённость линий (по горизонтали — minX…maxX, по вертикали — minY…maxY).
    case cross(CGPoint, CGRect)
    case rect(CGRect)
    case line(CGPoint, CGPoint)

    var text: String {
        switch self {
        case let .cross(_, r), let .rect(r):
            return "\(Ruler.num(r.width)) × \(Ruler.num(r.height))"
        case let .line(a, b):
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
            let angle = Int((atan2(dy, dx) * 180 / .pi).rounded())
            return "\(Ruler.num(hypot(dx, dy)))  ·  \(Ruler.num(dx)) × \(Ruler.num(dy))  ·  \(angle)°"
        }
    }

    var isCross: Bool { if case .cross = self { true } else { false } }
}

/// Линейка: экран замирает; от курсора линии до ближайших краёв, протяжка — рамка (поджимается к содержимому,
/// с ⌥ — нет), с ⇧ — отрезок между точками. Щелчок оставляет замер, ⌘C копирует последний, ⌫ убирает, esc — выход.
final class RulerSession {
    nonisolated deinit {}
    private struct Entry {
        let panel: OverlayPanel
        let screen: NSScreen
        let view: RulerView
        /// Пикселей на точку у кадра этого экрана.
        let scale: CGFloat
        var map: PixelMap?
    }

    private var entries: [Entry] = []
    private var pinned: [(screen: Int, measure: Measure)] = []
    private var live: (screen: Int, measure: Measure)?
    private var start: CGPoint?
    private var startScreen: Int?
    private var dragging = false
    private var keyToken: InputHandlerToken?
    private let hub: InputHub?
    private var previous: NSRunningApplication?
    private(set) var running = false
    var onFinish: () -> Void = {}
    var onLog: (String) -> Void = { _ in }
    /// Самопроверка: модификаторы вместо настоящих клавиш.
    var forceShift: Bool?
    var forceOption: Bool?
    private static let dragThreshold: CGFloat = 4

    init(hub: InputHub?) { self.hub = hub }

    /// Начать. `images` — готовые кадры (самопроверка на тестовой картинке): подложки только на этих экранах.
    func begin(images: [CGDirectDisplayID: CGImage]? = nil) {
        guard !running else { return }
        running = true
        keyToken = hub?.register(owner: "capture.ruler", priority: 400, events: [.keyDown, .keyUp]) { [weak self] type, event in
            guard let self, self.running else { return .pass }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard !self.entries.isEmpty || code == 53 else { return .pass }
            let cmd = event.flags.contains(.maskCommand), down = type == .keyDown
            DispatchQueue.main.async { if down { self.key(code, command: cmd) } }
            return .swallow
        }
        if let images { show(images); return }
        Task { @MainActor in
            let frames = await Grabber.displays(NSScreen.screens)
            guard self.running else { return }
            guard !frames.isEmpty else {
                self.finish()
                Toasts.shared.show(String(localized: "Не удалось снять экран для линейки"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
                return
            }
            self.show(frames)
        }
    }

    private func show(_ frames: [CGDirectDisplayID: CGImage]) {
        let mouse = NSEvent.mouseLocation
        for s in NSScreen.screens {
            guard let img = frames[s.displayID] else { continue }
            let p = OverlayPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            CaptureExclusion.add(p)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .screenSaver
            p.hidesOnDeactivate = false
            p.acceptsMouseMovedEvents = true
            p.ignoresMouseEvents = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.onKey = { [weak self] code, down, _ in
                if down { self?.key(Int(code), command: NSEvent.modifierFlags.contains(.command)) }
            }
            let i = entries.count
            let view = RulerView(image: img, size: s.frame.size, scale: s.backingScaleFactor)
            view.onDown = { [weak self] p in self?.down(p, screen: i) }
            view.onDrag = { [weak self] p in self?.drag(p, screen: i) }
            view.onUp = { [weak self] p in self?.up(p, screen: i) }
            view.onMove = { [weak self] p in self?.move(p, screen: i) }
            view.onCancel = { [weak self] in self?.finish() }
            p.contentView = view
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
            entries.append(Entry(panel: p, screen: s, view: view, scale: CGFloat(img.width) / max(s.frame.width, 1), map: nil))
            if NSMouseInRect(mouse, s.frame, false) { view.showHint(Self.hint) }
            // Таблица пикселей — не в главном потоке: на большом экране это десятки миллисекунд.
            let frame = UncheckedImage(img)
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let map = PixelMap(frame.image)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.running, i < self.entries.count else { return }
                    self.entries[i].map = map
                    if self.start == nil { self.refreshHover() }
                }
            }
        }
        guard !entries.isEmpty else { finish(); return }
        if entries.allSatisfy({ !NSMouseInRect(mouse, $0.screen.frame, false) }) { entries[0].view.showHint(Self.hint) }
        BackgroundCursor.allow()
        previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        (entries.first { NSMouseInRect(mouse, $0.screen.frame, false) } ?? entries.first)?.panel.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.set()
        onLog("ruler: открыта, экранов \(entries.count)")
    }

    private static let hint = String(localized: "Щелчок: замер  ·  протяни: рамка  ·  ⇧: от точки к точке  ·  ⌘C: копировать  ·  esc: выход")

    // MARK: Мышь

    private func local(_ m: NSPoint, _ i: Int) -> CGPoint {
        let f = entries[i].screen.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func refreshHover() {
        let m = NSEvent.mouseLocation
        if let i = entries.firstIndex(where: { NSMouseInRect(m, $0.screen.frame, false) }) { move(local(m, i), screen: i) }
    }

    /// Точка — в центр её пикселя: замеры между точками получаются целыми пикселями.
    private func snap(_ p: CGPoint, _ i: Int) -> CGPoint {
        let s = entries[i].scale, size = entries[i].screen.frame.size
        let x = min(max(p.x, 0), size.width - 0.01), y = min(max(p.y, 0), size.height - 0.01)
        return CGPoint(x: ((x * s).rounded(.down) + 0.5) / s, y: ((y * s).rounded(.down) + 0.5) / s)
    }

    /// Перекрестие до краёв от точки.
    private func cross(at p: CGPoint, _ i: Int) -> Measure? {
        guard let map = entries[i].map else { return nil }
        let s = entries[i].scale
        let px = Int(p.x * s), py = Int(p.y * s)
        let sp = map.span(x: px, y: py)
        let r = CGRect(x: CGFloat(sp.x0) / s, y: CGFloat(sp.y0) / s,
                       width: CGFloat(sp.x1 - sp.x0 + 1) / s, height: CGFloat(sp.y1 - sp.y0 + 1) / s)
        return .cross(snap(p, i), r)
    }

    private func move(_ p: CGPoint, screen i: Int) {
        guard start == nil, i < entries.count else { return }
        let old = live?.screen
        live = cross(at: p, i).map { (i, $0) }
        if let old, old != i { render(old) }
        render(i)
    }

    private func down(_ p: CGPoint, screen i: Int) {
        start = p
        startScreen = i
        dragging = false
    }

    private func drag(_ p: CGPoint, screen i: Int) {
        guard let s0 = start, let si = startScreen, si == i else { return }
        if !dragging {
            guard max(abs(p.x - s0.x), abs(p.y - s0.y)) >= Self.dragThreshold else { return }
            dragging = true
        }
        let a = snap(s0, i), b = snap(p, i)
        if forceShift ?? NSEvent.modifierFlags.contains(.shift) {
            live = (i, .line(a, b))
        } else {
            // Рамка — по границам пикселей, обе точки внутрь.
            let s = entries[i].scale
            let lo = CGPoint(x: min(a.x, b.x) - 0.5 / s, y: min(a.y, b.y) - 0.5 / s)
            let hi = CGPoint(x: max(a.x, b.x) + 0.5 / s, y: max(a.y, b.y) + 0.5 / s)
            live = (i, .rect(CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y)))
        }
        render(i)
    }

    private func up(_ p: CGPoint, screen i: Int) {
        guard let si = startScreen else { return }
        let wasDrag = dragging
        start = nil
        startScreen = nil
        dragging = false
        guard let l = live, l.screen == si else { refreshHover(); return }
        if !wasDrag {
            if l.measure.isCross { pin(l.measure, si) }
        } else if case let .rect(r) = l.measure {
            pin(.rect(forceOption ?? NSEvent.modifierFlags.contains(.option) ? r : tight(r, si)), si)
        } else {
            pin(l.measure, si)
        }
        live = nil
        if i == si { move(p, screen: i) } else { render(si); refreshHover() }
    }

    /// Рамка, поджатая к тому, что внутри. Внутри пусто — как протянули.
    private func tight(_ r: CGRect, _ i: Int) -> CGRect {
        guard let map = entries[i].map else { return r }
        let s = entries[i].scale
        guard let t = map.trim(x0: Int((r.minX * s).rounded()), y0: Int((r.minY * s).rounded()),
                               x1: Int((r.maxX * s).rounded()) - 1, y1: Int((r.maxY * s).rounded()) - 1) else { return r }
        return CGRect(x: CGFloat(t.x0) / s, y: CGFloat(t.y0) / s, width: CGFloat(t.x1 - t.x0 + 1) / s, height: CGFloat(t.y1 - t.y0 + 1) / s)
    }

    private func pin(_ m: Measure, _ i: Int) {
        pinned.append((i, m))
        render(i, pop: true)
        onLog("ruler: оставлен \(m.text)")
    }

    private func render(_ i: Int, pop: Bool = false) {
        guard i < entries.count else { return }
        entries[i].view.render(live: live?.screen == i ? live?.measure : nil,
                               pinned: pinned.filter { $0.screen == i }.map(\.measure), pop: pop)
    }

    // MARK: Клавиши

    private func key(_ code: Int, command: Bool) {
        guard running else { return }
        switch code {
        case 53: finish()
        case 8 where command: copy()
        case 51, 117: undo()
        case 6 where command: undo()
        default: break
        }
    }

    private func copy() {
        guard let m = pinned.last ?? live else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(m.measure.text, forType: .string)
        entries[m.screen].view.showHint(String(localized: "Скопировано: \(m.measure.text)"))
        onLog("ruler: скопировано \(m.measure.text)")
    }

    private func undo() {
        guard let last = pinned.popLast() else { return }
        render(last.screen)
    }

    func finish() {
        guard running else { return }
        running = false
        if let keyToken { hub?.unregister(keyToken) }
        keyToken = nil
        for e in entries { e.panel.orderOut(nil) }
        entries = []
        pinned = []
        live = nil
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        previous = nil
        onLog("ruler: закрыта")
        onFinish()
    }

    // MARK: Самопроверка (координаты подложки первого экрана)

    var ready: Bool { entries.first?.map != nil }
    var debugWindowNumber: Int { entries.first?.panel.windowNumber ?? 0 }
    var debugLive: String { live?.measure.text ?? "-" }
    var debugPinned: [String] { pinned.map { "\($0.measure)" } }

    func debugMove(_ p: CGPoint) { move(p, screen: 0) }
    func debugClick(_ p: CGPoint) { move(p, screen: 0); down(p, screen: 0); up(p, screen: 0) }
    func debugDrag(_ a: CGPoint, _ b: CGPoint) {
        move(a, screen: 0)
        down(a, screen: 0)
        for k in 1...8 {
            let t = CGFloat(k) / 8
            drag(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), screen: 0)
        }
        up(b, screen: 0)
    }
    func debugKey(_ code: Int, command: Bool) { key(code, command: command) }
}

/// Подложка линейки: замороженный кадр и замеры слоями (на движение мыши перерисовывается только живой замер).
final class RulerView: NSView {
    nonisolated deinit {}
    var onDown: (CGPoint) -> Void = { _ in }
    var onDrag: (CGPoint) -> Void = { _ in }
    var onUp: (CGPoint) -> Void = { _ in }
    var onMove: (CGPoint) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private let size: CGSize
    private let root = CALayer()
    private let background = CALayer()
    private let pinUnder = CAShapeLayer()
    private let pinLine = CAShapeLayer()
    private let liveUnder = CAShapeLayer()
    private let liveLine = CAShapeLayer()
    private let pinLabels = CALayer()
    private let liveLabel: RulerLabel
    private let hint: RulerLabel
    private var shownPinned: [String] = []
    private var hintGeneration = 0
    /// Замер — то, что сейчас выделено на экране: акцентный цвет, как у выбора по всему приложению.
    private let tint = NSColor(Palette.accent)

    init(image: CGImage, size: CGSize, scale: CGFloat) {
        self.size = size
        liveLabel = RulerLabel(scale: scale)
        hint = RulerLabel(scale: scale)
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layer = CALayer()
        root.isGeometryFlipped = true
        root.frame = CGRect(origin: .zero, size: size)
        layer?.addSublayer(root)
        background.frame = root.bounds
        background.contents = image
        background.contentsGravity = .resize
        background.magnificationFilter = .nearest
        for l in [pinUnder, liveUnder] {
            l.fillColor = nil
            l.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
            l.lineWidth = 3
        }
        for l in [pinLine, liveLine] {
            l.fillColor = tint.withAlphaComponent(0.12).cgColor
            l.strokeColor = tint.cgColor
            l.lineWidth = 1
        }
        for l in [pinUnder, pinLine, liveUnder, liveLine] { l.frame = root.bounds }
        pinLabels.frame = root.bounds
        for l: CALayer in [background, pinUnder, pinLine, pinLabels, liveUnder, liveLine, liveLabel, hint] { root.addSublayer(l) }
        hint.opacity = 0
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect, .cursorUpdate], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(live: Measure?, pinned: [Measure], pop: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let livePath = live.map(Self.path)
        liveUnder.path = livePath
        liveLine.path = livePath
        if let live {
            liveLabel.isHidden = false
            liveLabel.text = live.text
            liveLabel.frame = labelFrame(for: live, label: liveLabel.bounds.size)
        } else {
            liveLabel.isHidden = true
        }
        let texts = pinned.map { "\($0)" }
        guard texts != shownPinned else { return }
        shownPinned = texts
        let all = CGMutablePath()
        for m in pinned { all.addPath(Self.path(m)) }
        pinUnder.path = all
        pinLine.path = all
        pinLabels.sublayers?.forEach { $0.removeFromSuperlayer() }
        for m in pinned {
            let l = RulerLabel(scale: liveLabel.contentsScale)
            l.text = m.text
            l.frame = labelFrame(for: m, label: l.bounds.size)
            pinLabels.addSublayer(l)
        }
        if pop, let last = pinLabels.sublayers?.last, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.88
            a.toValue = 1
            a.damping = 14
            a.stiffness = 380
            a.duration = a.settlingDuration
            last.add(a, forKey: "pop")
        }
    }

    /// Подсказка внизу экрана; сама уходит через несколько секунд.
    func showHint(_ text: String) {
        hintGeneration += 1
        let g = hintGeneration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hint.text = text
        let s = hint.bounds.size
        hint.frame = CGRect(x: (size.width - s.width) / 2, y: size.height - s.height - 72, width: s.width, height: s.height)
        hint.opacity = 1
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.hintGeneration == g else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            self.hint.opacity = 0
            CATransaction.commit()
        }
    }

    private static func path(_ m: Measure) -> CGPath {
        let p = CGMutablePath()
        let cap: CGFloat = 4
        switch m {
        case let .cross(c, r):
            p.move(to: CGPoint(x: r.minX, y: c.y)); p.addLine(to: CGPoint(x: r.maxX, y: c.y))
            p.move(to: CGPoint(x: c.x, y: r.minY)); p.addLine(to: CGPoint(x: c.x, y: r.maxY))
            for x in [r.minX, r.maxX] { p.move(to: CGPoint(x: x, y: c.y - cap)); p.addLine(to: CGPoint(x: x, y: c.y + cap)) }
            for y in [r.minY, r.maxY] { p.move(to: CGPoint(x: c.x - cap, y: y)); p.addLine(to: CGPoint(x: c.x + cap, y: y)) }
        case let .rect(r):
            p.addRect(r)
        case let .line(a, b):
            p.move(to: a); p.addLine(to: b)
            for e in [a, b] { p.addEllipse(in: CGRect(x: e.x - 3, y: e.y - 3, width: 6, height: 6)) }
        }
        return p
    }

    /// Где подпись: у перекрестия — у курсора, у рамки — под ней (нет места — над ней, потом внутри), у отрезка — у середины.
    private func labelFrame(for m: Measure, label s: CGSize) -> CGRect {
        var o: CGPoint
        switch m {
        case let .cross(c, _):
            o = CGPoint(x: c.x + 14, y: c.y + 14)
            if o.x + s.width > size.width - 4 { o.x = c.x - 14 - s.width }
            if o.y + s.height > size.height - 4 { o.y = c.y - 14 - s.height }
        case let .rect(r):
            o = CGPoint(x: r.midX - s.width / 2, y: r.maxY + 6)
            if o.y + s.height > size.height - 4 { o.y = r.minY - 6 - s.height }
            if o.y < 4 { o.y = r.minY + 6 }
        case let .line(a, b):
            // Сбоку от отрезка, по перпендикуляру (вверх), чтобы плашка не легла на линию.
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1)
            var n = CGPoint(x: dy / len, y: -dx / len)
            if n.y > 0 { n = CGPoint(x: -n.x, y: -n.y) }
            let clear = (abs(n.x) * s.width + abs(n.y) * s.height) / 2 + 8
            o = CGPoint(x: (a.x + b.x) / 2 + n.x * clear - s.width / 2, y: (a.y + b.y) / 2 + n.y * clear - s.height / 2)
        }
        o.x = min(max(o.x, 4), size.width - s.width - 4)
        o.y = min(max(o.y, 4), size.height - s.height - 4)
        return CGRect(origin: o, size: s)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func p(_ e: NSEvent) -> CGPoint {
        let l = convert(e.locationInWindow, from: nil)
        return CGPoint(x: l.x, y: bounds.height - l.y)
    }

    override func mouseMoved(with e: NSEvent) { NSCursor.crosshair.set(); onMove(p(e)) }
    override func mouseDown(with e: NSEvent) { NSCursor.crosshair.set(); onDown(p(e)) }
    override func mouseDragged(with e: NSEvent) { NSCursor.crosshair.set(); onDrag(p(e)) }
    override func mouseUp(with e: NSEvent) { onUp(p(e)) }
    override func rightMouseDown(with e: NSEvent) { onCancel() }
}

/// Плашка с цифрами: тёмная капсула, белый моноширинный текст; размер — по тексту.
nonisolated final class RulerLabel: CALayer {
    private let textLayer = CATextLayer()
    nonisolated(unsafe) private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    init(scale: CGFloat) {
        super.init()
        contentsScale = scale
        backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        cornerRadius = 10
        // Тонкая светлая кромка — плашку видно и на чёрном.
        borderWidth = 0.5
        borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.35
        shadowRadius = 6
        shadowOffset = CGSize(width: 0, height: 2)
        textLayer.font = Self.font
        textLayer.fontSize = 11
        textLayer.foregroundColor = NSColor.white.cgColor
        textLayer.alignmentMode = .center
        textLayer.contentsScale = scale
        addSublayer(textLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    var text: String = "" {
        didSet {
            textLayer.string = text
            let w = ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + 18
            bounds = CGRect(x: 0, y: 0, width: w, height: 20)
            textLayer.frame = CGRect(x: 0, y: 3, width: w, height: 16)
        }
    }
}
