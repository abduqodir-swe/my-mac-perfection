import AppKit
import Core
import SwiftUI

/// Как выделять область: по замороженному кадру (видео и меню не убегут, есть лупа) или по живому экрану.
enum SelectionStyle: String, CaseIterable, Identifiable {
    case frozen, live
    var id: String { rawValue }
    var title: String {
        switch self {
        case .frozen: "Замороженный экран"
        case .live: "Живой экран"
        }
    }
}

final class OverlayModel {
    /// Замороженный кадр экрана (в режиме «Замороженный экран»).
    var frozen: CGImage?
    var scale: CGFloat = 2
    var size: CGSize = .zero
    /// Выделение в координатах окна (начало сверху слева).
    var selection: CGRect?
    var cursor: CGPoint?
    var windowMode = false
    var windowRect: CGRect?
    var textMode = false
    var visible = false
}

/// Сеанс выделения: по окну-подложке на каждый экран. Мышь — в окнах, Esc и пробел — через перехватчик.
final class SelectionSession {
    enum Result {
        /// Область; `image` — готовый кадр (замороженный режим) или nil (снять живой экран).
        case area(NSRect, NSScreen, CGImage?)
        case window(CGWindowID, NSRect, NSScreen)
        case cancel
    }

    private var panels: [(panel: NSPanel, model: OverlayModel, screen: NSScreen, view: OverlayView)] = []
    /// Приложение, что было впереди: вернём ему фокус после выделения.
    private var previous: NSRunningApplication?
    private var done: ((Result) -> Void)?
    private var keyToken: InputHandlerToken?
    private let hub: InputHub
    private var start: CGPoint?
    private var lastWindowCheck = Date.distantPast
    private var startScreen: Int?
    private(set) var running = false
    private let textMode: Bool

    init(hub: InputHub, textMode: Bool) {
        self.hub = hub
        self.textMode = textMode
    }

    /// Начать. В замороженном режиме сначала снимаются все экраны, потом появляются подложки.
    func begin(style: SelectionStyle, completion: @escaping (Result) -> Void) {
        guard !running else { return }
        running = true
        done = completion
        Task { @MainActor in
            var frozen: [CGDirectDisplayID: CGImage] = [:]
            if style == .frozen {
                for s in NSScreen.screens {
                    if let img = try? await Grabber.display(s) { frozen[s.displayID] = img }
                }
            }
            guard running else { return }
            show(frozen: frozen)
        }
    }

    private func show(frozen: [CGDirectDisplayID: CGImage]) {
        for s in NSScreen.screens {
            let model = OverlayModel()
            model.frozen = frozen[s.displayID]
            model.scale = s.backingScaleFactor
            model.size = s.frame.size
            model.textMode = textMode
            let p = OverlayPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .screenSaver
            p.hidesOnDeactivate = false
            p.acceptsMouseMovedEvents = true
            // Явно false: иначе щелчок по прозрачным местам (живой экран, «дырка» над окном под курсором)
            // уходит окну под подложкой — оно встаёт в фокус, а выделение не начинается.
            p.ignoresMouseEvents = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let i = panels.count
            let view = OverlayView(model: model)
            view.onDown = { [weak self] p in self?.down(p, screen: i) }
            view.onDrag = { [weak self] p in self?.drag(p, screen: i) }
            view.onUp = { [weak self] p in self?.up(p, screen: i) }
            view.onMove = { [weak self] p in self?.move(p, screen: i) }
            view.onCancel = { [weak self] in self?.finish(.cancel) }
            p.contentView = view
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
            panels.append((p, model, s, view))
            view.render()
        }
        // Курсор-прицел: приложение — вперёд (если система позволит), и в любом случае разрешаем
        // ставить курсор из фона, иначе система оставляет стрелку чужого приложения.
        BackgroundCursor.allow()
        previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        let m0 = NSEvent.mouseLocation
        (panels.first { NSMouseInRect(m0, $0.screen.frame, false) } ?? panels.first)?.panel.makeKeyAndOrderFront(nil)
        keyToken = hub.register(owner: "capture.selection", priority: 400, events: [.keyDown, .keyUp]) { [weak self] type, event in
            guard let self, self.running else { return .pass }
            if type == .keyDown {
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                DispatchQueue.main.async {
                    if code == 53 { self.finish(.cancel) }
                    if code == 49, !self.textMode { self.toggleWindowMode() }
                }
            }
            return .swallow
        }
        // Курсор сразу на месте — показать лупу и окно под ним.
        let m = NSEvent.mouseLocation
        if let i = panels.firstIndex(where: { NSMouseInRect(m, $0.screen.frame, false) }) {
            move(local(m, i), screen: i)
        }
        NSCursor.crosshair.set()
    }

    private func local(_ m: NSPoint, _ i: Int) -> CGPoint {
        let f = panels[i].screen.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func toggleWindowMode() {
        for e in panels {
            e.model.windowMode.toggle()
            e.model.selection = nil
            e.view.render()
        }
        start = nil
        let m = NSEvent.mouseLocation
        if let i = panels.firstIndex(where: { NSMouseInRect(m, $0.screen.frame, false) }) { move(local(m, i), screen: i) }
    }

    // MARK: Мышь

    private func move(_ p: CGPoint, screen i: Int) {
        for (j, entry) in panels.enumerated() where j != i && entry.model.cursor != nil {
            entry.model.cursor = nil; entry.model.windowRect = nil; entry.view.render()
        }
        let model = panels[i].model
        model.cursor = p
        // Окно под курсором ищем не чаще 30 раз в секунду: список окон WindowServer дорогой.
        if start == nil, Date().timeIntervalSince(lastWindowCheck) > 0.033 {
            lastWindowCheck = Date()
            model.windowRect = windowRect(at: p, screen: i)
        }
        panels[i].view.render()
    }

    private func down(_ p: CGPoint, screen i: Int) {
        start = p
        startScreen = i
    }

    private func drag(_ p: CGPoint, screen i: Int) {
        guard let start, let si = startScreen, !panels[si].model.windowMode else { return }
        let model = panels[si].model
        // Курсор ушёл на другой экран — выделение остаётся в пределах своего.
        let q = i == si ? p : CGPoint(x: min(max(p.x, 0), model.size.width), y: min(max(p.y, 0), model.size.height))
        model.cursor = q
        model.windowRect = nil
        model.selection = CGRect(x: min(start.x, q.x), y: min(start.y, q.y), width: abs(q.x - start.x), height: abs(q.y - start.y))
        panels[si].view.render()
    }

    private func up(_ p: CGPoint, screen i: Int) {
        guard let si = startScreen else { return }
        let entry = panels[si]
        defer { start = nil; startScreen = nil }
        let sel = entry.model.selection ?? .zero
        // Щелчок без протяжки или режим окна — снимок окна под курсором (для текста — его область).
        if entry.model.windowMode || sel.width < 4 || sel.height < 4 {
            guard let r = entry.model.windowRect, let hit = Self.window(at: cocoa(p, si)) else {
                entry.model.selection = nil
                entry.view.render()
                return
            }
            if textMode { finishArea(r, si) } else { finish(.window(hit.id, globalRect(r, si), entry.screen)) }
            return
        }
        finishArea(sel, si)
    }

    private func finishArea(_ sel: CGRect, _ si: Int) {
        let entry = panels[si]
        let rect = globalRect(sel, si)
        var img: CGImage?
        if let f = entry.model.frozen {
            let s = entry.model.scale
            img = f.cropping(to: CGRect(x: sel.minX * s, y: sel.minY * s, width: sel.width * s, height: sel.height * s).integral)
        }
        finish(.area(rect, entry.screen, img))
    }

    private func cocoa(_ p: CGPoint, _ i: Int) -> NSPoint {
        let f = panels[i].screen.frame
        return NSPoint(x: f.minX + p.x, y: f.maxY - p.y)
    }

    private func globalRect(_ r: CGRect, _ i: Int) -> NSRect {
        let f = panels[i].screen.frame
        return NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Рамка окна под точкой в координатах окна-подложки.
    private func windowRect(at p: CGPoint, screen i: Int) -> CGRect? {
        guard let hit = Self.window(at: cocoa(p, i)) else { return nil }
        let f = panels[i].screen.frame
        let primary = NSScreen.screens.first?.frame.maxY ?? f.maxY
        // Рамка WindowServer — в координатах сверху слева от главного экрана.
        return CGRect(x: hit.bounds.minX - f.minX, y: hit.bounds.minY - (primary - f.maxY), width: hit.bounds.width, height: hit.bounds.height)
    }

    /// Верхнее чужое окно под точкой Cocoa.
    static func window(at m: NSPoint) -> (id: CGWindowID, bounds: CGRect)? {
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: primary - m.y)
        let own = ProcessInfo.processInfo.processIdentifier
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  (w[kCGWindowLayer as String] as? Int ?? 0) < Int(CGWindowLevelForKey(.mainMenuWindow)),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let id = w[kCGWindowNumber as String] as? CGWindowID else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.contains(p), r.width > 20, r.height > 20 { return (id, r) }
        }
        return nil
    }

    func finish(_ r: Result) {
        guard running else { return }
        running = false
        if let keyToken { hub.unregister(keyToken) }
        keyToken = nil
        for e in panels { e.panel.orderOut(nil) }
        panels = []
        // Фокус — обратно тому, кто был впереди.
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        previous = nil
        let d = done
        done = nil
        // Дать подложкам уйти с экрана до живого снимка.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { d?(r) }
    }

    /// Самопроверка: выделить область программно (координаты Cocoa).
    func debugSelect(_ rect: NSRect) {
        guard let i = panels.firstIndex(where: { $0.screen.frame.intersects(rect) }) else { return }
        let f = panels[i].screen.frame
        let sel = CGRect(x: rect.minX - f.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
        panels[i].model.selection = sel
        panels[i].view.render()
        finishArea(sel, i)
    }

    var ready: Bool { !panels.isEmpty }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Окно-подложка: ловит мышь само и рисует слоями (без SwiftUI: на каждое движение мыши
/// перерисовывается только то, что поменялось, и лупа не отстаёт от курсора).
final class OverlayView: NSView {
    var onDown: (CGPoint) -> Void = { _ in }
    var onDrag: (CGPoint) -> Void = { _ in }
    var onUp: (CGPoint) -> Void = { _ in }
    var onMove: (CGPoint) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private let model: OverlayModel
    private let root = CALayer()
    private let background = CALayer()
    private let dim = CAShapeLayer()
    private let windowFrame = CAShapeLayer()
    private let selectionFrame = CAShapeLayer()
    private let sizeLabel = CATextLayer()
    private let sizeBack = CALayer()
    private let loupe = CALayer()
    private let loupeImage = CALayer()
    private let loupeCenter = CALayer()
    private let loupeLabel = CATextLayer()
    private let loupeLabelBack = CALayer()
    private let tint = NSColor(ModuleColor.capture.color)
    static let loupeSize: CGFloat = 132
    static let loupePixels = 15

    init(model: OverlayModel) {
        self.model = model
        super.init(frame: NSRect(origin: .zero, size: model.size))
        wantsLayer = true
        layer = CALayer()
        let scale = model.scale
        root.isGeometryFlipped = true
        // Почти невидимая заливка: у подложки не остаётся полностью прозрачных мест, мимо которых проходит щелчок.
        root.backgroundColor = NSColor.black.withAlphaComponent(0.004).cgColor
        root.frame = CGRect(origin: .zero, size: model.size)
        layer?.addSublayer(root)
        background.frame = root.bounds
        background.contents = model.frozen
        background.contentsGravity = .resize
        dim.fillRule = .evenOdd
        windowFrame.fillColor = nil
        windowFrame.lineWidth = 2
        selectionFrame.fillColor = nil
        selectionFrame.lineWidth = 1.2
        selectionFrame.strokeColor = (model.textMode ? tint : .white).cgColor
        sizeBack.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        sizeBack.cornerRadius = 9
        for t in [sizeLabel, loupeLabel] {
            t.fontSize = 11
            t.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            t.foregroundColor = NSColor.white.cgColor
            t.alignmentMode = .center
            t.contentsScale = scale
        }
        sizeBack.addSublayer(sizeLabel)
        loupe.bounds = CGRect(x: 0, y: 0, width: Self.loupeSize, height: Self.loupeSize)
        loupe.cornerRadius = 12
        loupe.masksToBounds = true
        loupe.borderWidth = 1
        loupe.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        loupe.backgroundColor = NSColor.black.cgColor
        loupeImage.frame = loupe.bounds
        loupeImage.magnificationFilter = .nearest
        loupeImage.contentsGravity = .resize
        let cell = Self.loupeSize / CGFloat(Self.loupePixels)
        loupeCenter.frame = CGRect(x: (Self.loupeSize - cell) / 2 - 1, y: (Self.loupeSize - cell) / 2 - 1, width: cell + 2, height: cell + 2)
        loupeCenter.borderColor = tint.cgColor
        loupeCenter.borderWidth = 1.5
        loupe.addSublayer(loupeImage)
        loupe.addSublayer(loupeCenter)
        loupeLabelBack.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        loupeLabelBack.cornerRadius = 8
        loupeLabelBack.addSublayer(loupeLabel)
        for l in [background, dim, windowFrame, selectionFrame, sizeBack, loupe, loupeLabelBack] { root.addSublayer(l) }
        for l in [loupe, loupeLabelBack] {
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.4
            l.shadowRadius = 8
            l.shadowOffset = CGSize(width: 0, height: 3)
        }
        loupe.masksToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect, .cursorUpdate], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Перерисовать по модели — без анимаций слоёв.
    func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let size = model.size
        let hole = model.selection ?? model.windowRect
        let path = CGMutablePath()
        path.addRect(CGRect(origin: .zero, size: size))
        if let hole {
            if model.selection == nil { path.addRoundedRect(in: hole, cornerWidth: 10, cornerHeight: 10) } else { path.addRect(hole) }
        }
        dim.path = path
        dim.fillColor = NSColor.black.withAlphaComponent(model.selection != nil || model.windowMode ? 0.38 : 0.2).cgColor

        if model.selection == nil, let r = model.windowRect {
            windowFrame.isHidden = false
            windowFrame.path = CGPath(roundedRect: r.insetBy(dx: 1, dy: 1), cornerWidth: 10, cornerHeight: 10, transform: nil)
            windowFrame.strokeColor = (model.windowMode ? tint : NSColor.white.withAlphaComponent(0.5)).cgColor
            windowFrame.lineWidth = model.windowMode ? 2 : 1
            windowFrame.fillColor = model.windowMode ? tint.withAlphaComponent(0.12).cgColor : nil
        } else {
            windowFrame.isHidden = true
        }

        if let s = model.selection {
            selectionFrame.isHidden = false
            sizeBack.isHidden = false
            selectionFrame.path = CGPath(rect: s.insetBy(dx: 0.6, dy: 0.6), transform: nil)
            sizeLabel.string = "\(Int(s.width.rounded())) × \(Int(s.height.rounded()))"
            let w = CGFloat((sizeLabel.string as? String)?.count ?? 9) * 7 + 14
            let y = s.maxY + 6 + 20 > size.height ? s.minY - 26 : s.maxY + 6
            sizeBack.frame = CGRect(x: min(max(s.minX, 4), size.width - w - 4), y: y, width: w, height: 20)
            sizeLabel.frame = CGRect(x: 0, y: 3, width: w, height: 16)
        } else {
            selectionFrame.isHidden = true
            sizeBack.isHidden = true
        }

        if let c = model.cursor, let f = model.frozen, !model.windowMode {
            loupe.isHidden = false
            loupeLabelBack.isHidden = false
            let n = Self.loupePixels, px = Int(c.x * model.scale), py = Int(c.y * model.scale)
            loupeImage.contents = f.cropping(to: CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n))
            let L = Self.loupeSize
            let x = c.x + 22 + L > size.width ? c.x - 22 - L : c.x + 22
            let y = c.y + 22 + L + 26 > size.height ? c.y - 22 - L - 26 : c.y + 22
            loupe.frame = CGRect(x: x, y: y, width: L, height: L)
            loupeLabel.string = "\(Int(c.x)), \(Int(c.y))"
            let w = CGFloat((loupeLabel.string as? String)?.count ?? 8) * 7 + 12
            loupeLabelBack.frame = CGRect(x: x + (L - w) / 2, y: y + L + 6, width: w, height: 18)
            loupeLabel.frame = CGRect(x: 0, y: 2, width: w, height: 16)
        } else {
            loupe.isHidden = true
            loupeLabelBack.isHidden = true
        }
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
    override func mouseDown(with e: NSEvent) { onDown(p(e)) }
    override func mouseDragged(with e: NSEvent) { NSCursor.crosshair.set(); onDrag(p(e)) }
    override func mouseUp(with e: NSEvent) { onUp(p(e)) }
    override func rightMouseDown(with e: NSEvent) { onCancel() }
}

/// Закрытое свойство WindowServer: приложению в фоне можно менять курсор (так делают все снимальщики экрана).
/// Нет символов — просто остаётся как есть.
enum BackgroundCursor {
    private typealias Main = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private static var done = false

    static func allow() {
        guard !done else { return }
        done = true
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let m = dlsym(sl, "SLSMainConnectionID"), let s = dlsym(sl, "SLSSetConnectionProperty") else { return }
        let main = unsafeBitCast(m, to: Main.self), set = unsafeBitCast(s, to: SetProperty.self)
        let cid = main()
        _ = set(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
