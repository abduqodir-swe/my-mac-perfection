import AppKit
import Core
import SwiftUI

/// Как выделять область: по замороженному кадру (видео и меню не убегут, есть лупа) или по живому экрану.
enum SelectionStyle: String, CaseIterable, Identifiable {
    case frozen, live
    var id: String { rawValue }
    var title: String {
        switch self {
        case .frozen: String(localized: "Замороженный экран")
        case .live: String(localized: "Живой экран")
        }
    }
}

final class OverlayModel {
    nonisolated deinit {}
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

/// Сеанс выделения: по окну-подложке на каждый экран. Мышь — в окнах, Esc и пробел — через перехватчик
/// (без него — через саму подложку).
final class SelectionSession {
    nonisolated deinit {}
    enum Result {
        /// Область; `image` — готовый кадр (замороженный режим) или nil (снять живой экран).
        case area(NSRect, NSScreen, CGImage?)
        case window(CGWindowID, NSRect, NSScreen)
        case cancel
    }

    private var panels: [(panel: NSPanel, model: OverlayModel, screen: NSScreen, view: OverlayView)] = []
    /// Приложение, что было впереди: вернём ему фокус, если сами его забрали.
    private var previous: NSRunningApplication?
    private var activated = false
    private var done: ((Result) -> Void)?
    private var keyToken: InputHandlerToken?
    private let hub: InputHub
    /// Точка нажатия и последняя точка протяжки — в координатах подложки `startScreen`.
    private var start: CGPoint?
    private var current: CGPoint?
    private var startScreen: Int?
    /// Протяжка началась: курсор ушёл от точки нажатия на `dragThreshold` и дальше. До этого — щелчок.
    private var dragging = false
    /// Пробел зажат во время протяжки — выделение едет целиком, как в системе.
    private var spaceHeld = false
    /// Пробел нажали до появления подложек — режим окна включится, когда они появятся.
    private var pendingSpace = false
    /// Список окон — один на сеанс: окно под курсором ищется в нём, без WindowServer на каждое движение.
    private var windows: [(id: CGWindowID, bounds: CGRect)] = []
    private(set) var running = false
    private let textMode: Bool
    private static let dragThreshold: CGFloat = 4

    init(hub: InputHub, textMode: Bool) {
        self.hub = hub
        self.textMode = textMode
    }

    /// Начать. В замороженном режиме сначала снимаются все экраны (не дольше секунды), потом появляются подложки.
    func begin(style: SelectionStyle, completion: @escaping (Result) -> Void) {
        guard !running else { return }
        running = true
        done = completion
        // Клавиши — сразу, ещё до подложек: Esc отменяет, пробел запоминается, остальное уходит приложению впереди.
        // Когда подложки на экране, перехватываются все клавиши.
        keyToken = hub.register(owner: "capture.selection", priority: 400, events: [.keyDown, .keyUp]) { [weak self] type, event in
            guard let self, self.running else { return .pass }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard !self.panels.isEmpty || code == 53 || (code == 49 && !self.textMode) else { return .pass }
            // Повтор — сразу, пока событие то самое.
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let down = type == .keyDown
            DispatchQueue.main.async { self.key(code, down: down, isRepeat: isRepeat) }
            return .swallow
        }
        let screens = style == .frozen ? NSScreen.screens : []
        Task { @MainActor in
            var frozen: [CGDirectDisplayID: CGImage] = [:]
            if !screens.isEmpty { frozen = await Grabber.displays(screens) }
            self.present(frozen)
        }
        if style == .frozen {
            // Кадры не успели за секунду — подложки без них, как на живом экране.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.present([:]) }
        }
    }

    private func present(_ frozen: [CGDirectDisplayID: CGImage]) {
        guard running, panels.isEmpty else { return }
        show(frozen: frozen)
    }

    private func show(frozen: [CGDirectDisplayID: CGImage]) {
        let still = !frozen.isEmpty
        // Сразу после кадров (замороженный режим) или при показе (живой).
        windows = Self.windowList()
        for s in NSScreen.screens {
            let model = OverlayModel()
            model.frozen = frozen[s.displayID]
            model.scale = s.backingScaleFactor
            model.size = s.frame.size
            model.textMode = textMode
            let p = OverlayPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            CaptureExclusion.add(p)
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
            p.onKey = { [weak self] code, down, rep in self?.key(Int(code), down: down, isRepeat: rep) }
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
        // Курсор-прицел: разрешаем ставить его из фона, иначе система оставляет стрелку чужого приложения.
        BackgroundCursor.allow()
        // Вперёд — только с замороженным кадром. На живом экране чужое приложение остаётся активным:
        // его меню и окна не гаснут, а наши окна не всплывают над тем, что выделяют.
        if still {
            previous = NSWorkspace.shared.frontmostApplication
            NSApp.activate()
            activated = true
        }
        let m = NSEvent.mouseLocation
        (panels.first { NSMouseInRect(m, $0.screen.frame, false) } ?? panels.first)?.panel.makeKeyAndOrderFront(nil)
        if pendingSpace, !textMode {
            pendingSpace = false
            toggleWindowMode()
        } else {
            // Курсор сразу на месте — показать лупу и окно под ним.
            refreshHover()
        }
        NSCursor.crosshair.set()
        if !still {
            // Живой экран под подложкой ещё меняется — список окон ещё раз чуть позже.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.running else { return }
                self.windows = Self.windowList()
                if self.start == nil { self.refreshHover() }
            }
        }
    }

    private func local(_ m: NSPoint, _ i: Int) -> CGPoint {
        let f = panels[i].screen.frame
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    /// Лупа и окно под курсором — по текущему положению мыши.
    private func refreshHover() {
        let m = NSEvent.mouseLocation
        if let i = panels.firstIndex(where: { NSMouseInRect(m, $0.screen.frame, false) }) { move(local(m, i), screen: i) }
    }

    /// Клавиши — из перехватчика или, без него, из самой подложки (53 — Esc, 49 — пробел).
    private func key(_ code: Int, down: Bool, isRepeat: Bool) {
        guard running else { return }
        if code == 53 {
            if down { finish(.cancel) }
            return
        }
        guard code == 49, !textMode else { return }
        guard down else { spaceHeld = false; return }
        // Зажатый пробел не щёлкает режимом на каждом повторе.
        guard !isRepeat else { return }
        if panels.isEmpty {
            pendingSpace.toggle()
        } else if start != nil {
            // Кнопка мыши нажата: при протяжке пробел двигает выделение, без неё — ничего.
            spaceHeld = dragging
        } else {
            toggleWindowMode()
        }
    }

    private func toggleWindowMode() {
        for e in panels {
            e.model.windowMode.toggle()
            e.model.selection = nil
            e.view.render()
        }
        resetPress()
        refreshHover()
    }

    private func resetPress() {
        start = nil
        current = nil
        startScreen = nil
        dragging = false
        spaceHeld = false
    }

    // MARK: Мышь

    private func move(_ p: CGPoint, screen i: Int) {
        for (j, entry) in panels.enumerated() where j != i && entry.model.cursor != nil {
            entry.model.cursor = nil; entry.model.windowRect = nil; entry.view.render()
        }
        let model = panels[i].model
        model.cursor = p
        if start == nil { model.windowRect = hit(at: p, screen: i)?.rect }
        panels[i].view.render()
    }

    private func down(_ p: CGPoint, screen i: Int) {
        // Подсветка — по точке нажатия: именно это окно снимет щелчок.
        move(p, screen: i)
        start = p
        current = p
        startScreen = i
        dragging = false
        spaceHeld = false
    }

    private func drag(_ p: CGPoint, screen i: Int) {
        guard let s0 = start, let si = startScreen, !panels[si].model.windowMode else { return }
        let model = panels[si].model
        // Выделение — только в пределах экрана, где нажали (протяжка за край и на другой экран не выводит его).
        let raw = i == si ? p : local(cocoa(p, i), si)
        let q = CGPoint(x: min(max(raw.x, 0), model.size.width), y: min(max(raw.y, 0), model.size.height))
        model.cursor = q
        if !dragging {
            // Дрожание руки при щелчке — ещё не протяжка.
            guard max(abs(q.x - s0.x), abs(q.y - s0.y)) >= Self.dragThreshold else {
                panels[si].view.render()
                return
            }
            dragging = true
            model.windowRect = nil
        }
        if spaceHeld, let c = current {
            // Пробел зажат — выделение едет целиком и не выходит за экран.
            let lo = CGPoint(x: min(s0.x, c.x), y: min(s0.y, c.y)), hi = CGPoint(x: max(s0.x, c.x), y: max(s0.y, c.y))
            let dx = min(max(q.x - c.x, -lo.x), model.size.width - hi.x)
            let dy = min(max(q.y - c.y, -lo.y), model.size.height - hi.y)
            start = CGPoint(x: s0.x + dx, y: s0.y + dy)
            current = CGPoint(x: c.x + dx, y: c.y + dy)
        } else {
            current = q
        }
        guard let a = start, let b = current else { return }
        model.selection = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        panels[si].view.render()
    }

    private func up(_ p: CGPoint, screen i: Int) {
        guard let si = startScreen, let press = start else { resetPress(); return }
        let entry = panels[si]
        let wasDrag = dragging
        resetPress()
        // Щелчок или режим окна — окно под точкой нажатия; id и рамка — из одного попадания.
        if entry.model.windowMode || !wasDrag {
            guard let hit = hit(at: press, screen: si) else {
                entry.model.selection = nil
                entry.view.render()
                return
            }
            // Для текста — область окна (finishArea обрежет её по экрану), для снимка — вся рамка окна.
            if textMode { finishArea(hit.rect, si) } else { finish(.window(hit.id, globalRect(hit.rect, si), entry.screen)) }
            return
        }
        let sel = entry.model.selection ?? .zero
        guard sel.width >= Self.dragThreshold, sel.height >= Self.dragThreshold else {
            // Протянули нарочно, но в нитку — не снимаем; подсветка окна — снова под курсором.
            entry.model.selection = nil
            entry.view.render()
            refreshHover()
            return
        }
        finishArea(sel, si)
    }

    private func finishArea(_ sel: CGRect, _ si: Int) {
        let entry = panels[si]
        // В пределах экрана и по пикселям дисплея: рамка снимка совпадает с картинкой.
        let rect = Grabber.snap(globalRect(sel, si), to: entry.screen)
        guard rect.width >= 1, rect.height >= 1 else { finish(.cancel); return }
        var img: CGImage?
        if let f = entry.model.frozen {
            let s = entry.model.scale, l = localRect(cocoa: rect, si)
            img = Self.ownedCrop(f, CGRect(x: (l.minX * s).rounded(), y: (l.minY * s).rounded(),
                                           width: (l.width * s).rounded(), height: (l.height * s).rounded()))
        }
        finish(.area(rect, entry.screen, img))
    }

    /// Вырезка — своей копией пикселей: `cropping` держит весь кадр экрана (закрепы на 5K копили сотни мегабайт).
    /// Цветовое пространство берём у кадра; не вышло — обычная вырезка.
    private static func ownedCrop(_ f: CGImage, _ r: CGRect) -> CGImage? {
        guard let c = f.cropping(to: r) else { return nil }
        guard let space = c.colorSpace,
              let ctx = CGContext(data: nil, width: c.width, height: c.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return c }
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return ctx.makeImage() ?? c
    }

    private func cocoa(_ p: CGPoint, _ i: Int) -> NSPoint {
        let f = panels[i].screen.frame
        return NSPoint(x: f.minX + p.x, y: f.maxY - p.y)
    }

    private func globalRect(_ r: CGRect, _ i: Int) -> NSRect {
        let f = panels[i].screen.frame
        return NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Прямоугольник Cocoa (глобальный) — в координаты подложки.
    private func localRect(cocoa r: NSRect, _ i: Int) -> CGRect {
        let f = panels[i].screen.frame
        return CGRect(x: r.minX - f.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Рамка WindowServer (сверху слева от главного экрана) — в координаты подложки.
    private func localRect(_ b: CGRect, _ i: Int) -> CGRect {
        let f = panels[i].screen.frame
        let primary = NSScreen.screens.first?.frame.maxY ?? f.maxY
        return CGRect(x: b.minX - f.minX, y: b.minY - (primary - f.maxY), width: b.width, height: b.height)
    }

    /// Окно под точкой подложки — по списку окон сеанса.
    private func hit(at p: CGPoint, screen i: Int) -> (id: CGWindowID, rect: CGRect)? {
        guard let w = Self.topWindow(in: windows, at: cocoa(p, i)) else { return nil }
        return (w.id, localRect(w.bounds, i))
    }

    /// Окна на экране, сверху вниз (рамки WindowServer: начало сверху слева у главного экрана).
    /// Свои обычные окна (настройки, редактор) тоже выбираются; служебные окна снимка — нет.
    private static func windowList() -> [(id: CGWindowID, bounds: CGRect)] {
        let excluded = CaptureExclusion.windowNumbers
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { w in
            guard let num = w[kCGWindowNumber as String] as? CGWindowID, !excluded.contains(num),
                  (w[kCGWindowLayer as String] as? Int ?? 0) < Int(CGWindowLevelForKey(.mainMenuWindow)),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let id = w[kCGWindowNumber as String] as? CGWindowID else { return nil }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width > 20, r.height > 20 else { return nil }
            return (id, r)
        }
    }

    /// Верхнее окно из списка под точкой Cocoa.
    private static func topWindow(in list: [(id: CGWindowID, bounds: CGRect)], at m: NSPoint) -> (id: CGWindowID, bounds: CGRect)? {
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: primary - m.y)
        return list.first { $0.bounds.contains(p) }
    }

    /// Верхнее окно под точкой Cocoa (свежий список окон).
    static func window(at m: NSPoint) -> (id: CGWindowID, bounds: CGRect)? {
        topWindow(in: windowList(), at: m)
    }

    func finish(_ r: Result) {
        guard running else { return }
        running = false
        if let keyToken { hub.unregister(keyToken) }
        keyToken = nil
        for e in panels { e.panel.orderOut(nil) }
        panels = []
        windows = []
        resetPress()
        pendingSpace = false
        // На живом экране приложение не активировалось, но меняло курсор в фоне — возвращаем стрелку явно.
        NSCursor.arrow.set()
        // Фокус — обратно тому, кто был впереди, если сами его забрали.
        if activated, let previous, previous != NSRunningApplication.current { previous.activate() }
        previous = nil
        activated = false
        let d = done
        done = nil
        // Дать подложкам уйти с экрана до живого снимка.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { d?(r) }
    }

    /// Самопроверка: выделить область программно (координаты Cocoa).
    func debugSelect(_ rect: NSRect) {
        guard let i = panels.firstIndex(where: { $0.screen.frame.intersects(rect) }) else { return }
        let sel = localRect(cocoa: rect, i)
        panels[i].model.selection = sel
        panels[i].view.render()
        finishArea(sel, i)
    }

    var ready: Bool { !panels.isEmpty }
}

final class OverlayPanel: NSPanel {
    nonisolated deinit {}
    /// Клавиши без перехватчика (нет «Универсального доступа», после аварийной комбинации): код, нажата ли, повтор ли.
    /// С перехватчиком сюда ничего не доходит — он забирает клавиши раньше.
    var onKey: (UInt16, Bool, Bool) -> Void = { _, _, _ in }

    override var canBecomeKey: Bool { true }
    override func keyDown(with e: NSEvent) { onKey(e.keyCode, true, e.isARepeat) }
    override func keyUp(with e: NSEvent) { onKey(e.keyCode, false, false) }
    override func cancelOperation(_ sender: Any?) { onKey(53, true, false) }
}

/// Окно-подложка: ловит мышь само и рисует слоями (без SwiftUI: на каждое движение мыши
/// перерисовывается только то, что поменялось, и лупа не отстаёт от курсора).
final class OverlayView: NSView {
    nonisolated deinit {}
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
            let n = Self.loupePixels, L = Self.loupeSize, cell = L / CGFloat(n)
            let px = min(max(Int(c.x * model.scale), 0), f.width - 1), py = min(max(Int(c.y * model.scale), 0), f.height - 1)
            // У края экрана часть лупы пустая (чёрный фон), а не растянутый обрезок. Слои перевёрнуты: y — сверху.
            let want = CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n)
            let part = want.intersection(CGRect(x: 0, y: 0, width: f.width, height: f.height))
            if part.isEmpty {
                loupeImage.contents = nil
            } else {
                loupeImage.contents = f.cropping(to: part)
                loupeImage.frame = CGRect(x: (part.minX - want.minX) * cell, y: (part.minY - want.minY) * cell,
                                          width: part.width * cell, height: part.height * cell)
            }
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
    override func mouseDown(with e: NSEvent) { NSCursor.crosshair.set(); onDown(p(e)) }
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
