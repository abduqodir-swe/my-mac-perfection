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

@Observable final class OverlayModel {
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

    private var panels: [(panel: NSPanel, model: OverlayModel, screen: NSScreen)] = []
    private var done: ((Result) -> Void)?
    private var keyToken: InputHandlerToken?
    private let hub: InputHub
    private var start: CGPoint?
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
            panels.append((p, model, s))
            withAnimation(.easeOut(duration: 0.12)) { model.visible = true }
        }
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
        NSCursor.crosshair.push()
    }

    private func local(_ m: NSPoint, _ i: Int) -> CGPoint {
        let f = panels[i].screen.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func toggleWindowMode() {
        for (_, model, _) in panels {
            withAnimation(.easeOut(duration: 0.12)) {
                model.windowMode.toggle()
                model.selection = nil
            }
        }
        start = nil
        let m = NSEvent.mouseLocation
        if let i = panels.firstIndex(where: { NSMouseInRect(m, $0.screen.frame, false) }) { move(local(m, i), screen: i) }
    }

    // MARK: Мышь

    private func move(_ p: CGPoint, screen i: Int) {
        for (j, entry) in panels.enumerated() where j != i { entry.model.cursor = nil; entry.model.windowRect = nil }
        let model = panels[i].model
        model.cursor = p
        if start == nil {
            let r = windowRect(at: p, screen: i)
            if model.windowRect != r {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { model.windowRect = r }
            }
        }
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
        NSCursor.pop()
        for (p, _, _) in panels { p.orderOut(nil) }
        panels = []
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
        finishArea(sel, i)
    }

    var ready: Bool { !panels.isEmpty }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Окно-подложка: ловит мышь само, рисует SwiftUI поверх.
final class OverlayView: NSView {
    var onDown: (CGPoint) -> Void = { _ in }
    var onDrag: (CGPoint) -> Void = { _ in }
    var onUp: (CGPoint) -> Void = { _ in }
    var onMove: (CGPoint) -> Void = { _ in }
    var onCancel: () -> Void = {}

    init(model: OverlayModel) {
        super.init(frame: .zero)
        let host = NSHostingView(rootView: OverlayContent(model: model))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect, .cursorUpdate], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func p(_ e: NSEvent) -> CGPoint {
        let l = convert(e.locationInWindow, from: nil)
        return CGPoint(x: l.x, y: bounds.height - l.y)
    }

    override func mouseMoved(with e: NSEvent) { NSCursor.crosshair.set(); onMove(p(e)) }
    override func mouseDown(with e: NSEvent) { onDown(p(e)) }
    override func mouseDragged(with e: NSEvent) { onDrag(p(e)) }
    override func mouseUp(with e: NSEvent) { onUp(p(e)) }
    override func rightMouseDown(with e: NSEvent) { onCancel() }
}

struct OverlayContent: View {
    let model: OverlayModel

    var body: some View {
        let tint = ModuleColor.capture.color
        ZStack(alignment: .topLeading) {
            if let f = model.frozen {
                Image(decorative: f, scale: model.scale).resizable().frame(width: model.size.width, height: model.size.height)
            }
            // Затемнение вне выделения или вне окна под курсором.
            let hole = model.selection ?? model.windowRect
            let corner: CGFloat = model.selection == nil ? 10 : 0
            Path { p in
                p.addRect(CGRect(origin: .zero, size: model.size))
                if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: corner, height: corner)) }
            }
            .fill(Color.black.opacity(model.selection != nil || model.windowMode ? 0.38 : 0.2), style: FillStyle(eoFill: true))
            if model.selection == nil, let r = model.windowRect {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(model.windowMode ? 0.12 : 0))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(model.windowMode ? tint : Color.white.opacity(0.5), lineWidth: model.windowMode ? 2 : 1))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
            }
            if let s = model.selection {
                Rectangle().strokeBorder(model.textMode ? tint : Color.white, lineWidth: 1.2)
                    .frame(width: max(s.width, 1), height: max(s.height, 1))
                    .offset(x: s.minX, y: s.minY)
                Text("\(Int(s.width.rounded())) × \(Int(s.height.rounded()))")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.7)))
                    .fixedSize()
                    .offset(x: s.minX, y: s.maxY + 6 > model.size.height - 24 ? s.minY - 26 : s.maxY + 6)
            }
            if let c = model.cursor, let f = model.frozen, !model.windowMode {
                Loupe(image: f, scale: model.scale, point: c, tint: tint)
                    .offset(x: c.x + 22 + 132 > model.size.width ? c.x - 22 - 132 : c.x + 22,
                            y: c.y + 22 + 150 > model.size.height ? c.y - 22 - 150 : c.y + 22)
            }
        }
        .frame(width: model.size.width, height: model.size.height, alignment: .topLeading)
        .opacity(model.visible ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }
}

/// Лупа: 15×15 пикселей вокруг курсора, крупно и без сглаживания; центр — рамкой.
struct Loupe: View {
    let image: CGImage
    let scale: CGFloat
    let point: CGPoint
    let tint: Color

    var body: some View {
        let n = 15, px = Int(point.x * scale), py = Int(point.y * scale)
        let crop = image.cropping(to: CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n))
        VStack(spacing: 4) {
            ZStack {
                Color.black
                if let crop { Image(decorative: crop, scale: 1).resizable().interpolation(.none) }
                Rectangle().strokeBorder(tint, lineWidth: 1.5).frame(width: 132.0 / 15 + 2, height: 132.0 / 15 + 2)
            }
            .frame(width: 132, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.6), lineWidth: 1))
            Text("\(Int(point.x)), \(Int(point.y))")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.7)))
        }
        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
    }
}
