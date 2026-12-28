import AppKit
import Core
import SwiftUI
import Vision
import os

/// Закреплённые снимки: окна поверх остальных, в натуральную величину там, где снимали; больше экрана — вписаны в экран.
/// Тянуть — за любое место; щелчок без сдвига — закреп активный (Esc — закрыть, ⌘C — копировать);
/// колесо или щипок — масштаб; ⌥ + колесо — прозрачность; крестик при наведении — закрыть.
final class PinCenter {
    nonisolated deinit {}
    private var pins: [PinPanel] = []
    var onCopy: (Shot) -> Void = { _ in }
    var onSave: (Shot) -> Void = { _ in }
    /// Снимок закрепа с его нынешней рамкой и экраном: вспышка и карточка — там, где закреп сейчас.
    var onRecognize: (Shot) -> Void = { _ in }
    /// «Править»: снимок закрепа (сам закреп прячется); `repin` — закрепить правку на месте закрепа вместо него,
    /// `restore` — вернуть спрятанный закреп, если редактор закрыли без «Закрепить» (после `repin` ничего не делает).
    /// Не подключено — закреп сразу возвращается, а не пропадает.
    var onEdit: (_ shot: Shot, _ repin: @escaping (Shot) -> Void, _ restore: @escaping () -> Void) -> Void = { _, _, restore in restore() }

    func pin(_ shot: Shot) { pin(shot, from: nil) }

    /// `card` — рамка миниатюры: снимок перелетает из неё на место закрепа.
    func pin(_ shot: Shot, from card: NSRect?) {
        let (frame, zoom) = Self.placement(for: shot)
        present(PinPanel(shot: shot, frame: frame, zoom: zoom), alpha: 1, from: card)
    }

    /// Где встаёт закреп и в каком масштабе. Обычный — в натуральную величину, верхним левым углом на месте съёмки.
    /// Больше ~85 % экрана (весь экран, длинный снимок с прокруткой) — вписан в экран с полями, верхом к верху области.
    /// Оба не залезают под строку меню и Dock: крестик всегда достижим.
    static func placement(for shot: Shot) -> (NSRect, CGFloat) {
        let natural = PinPanel.naturalSize(of: shot)
        let v = shot.screen.visibleFrame
        let big = natural.width > v.width * 0.85 || natural.height > v.height * 0.85
        let zoom = big ? min(1, (v.width - 40) / natural.width, (v.height - 40) / natural.height) : 1
        let size = NSSize(width: natural.width * zoom, height: natural.height * zoom)
        var f = NSRect(x: big ? shot.rect.midX - size.width / 2 : shot.rect.minX, y: shot.rect.maxY - size.height,
                       width: size.width, height: size.height)
        if !v.intersects(f) { f.origin = NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2) }
        let box = big ? v.insetBy(dx: 20, dy: 20) : v
        if !box.contains(f) {
            f.origin.x = min(max(f.minX, box.minX), box.maxX - f.width)
            f.origin.y = min(max(f.minY, box.minY), box.maxY - f.height)
        }
        return (f, zoom)
    }

    private func present(_ p: PinPanel, alpha: CGFloat, from card: NSRect?) {
        let shot = p.shot
        p.onClose = { [weak self, weak p] in
            guard let p else { return }
            self?.pins.removeAll { $0 === p }
        }
        p.menuActions = PinActions(
            copy: { [weak self] in self?.onCopy(shot) },
            save: { [weak self] in self?.onSave(shot) },
            edit: { [weak self, weak p] in if let p { self?.edit(p) } },
            // Распознаём там, где закреп сейчас, а не на месте съёмки.
            recognize: { [weak self, weak p] in
                guard let p else { return }
                self?.onRecognize(Shot(image: shot.image, rect: p.frame, screen: p.screen ?? shot.screen, scale: shot.scale))
            })
        pins.append(p)
        p.alphaValue = 0
        p.orderFrontRegardless()
        p.prepare { [weak p] image in
            guard let p, p.isVisible else { return }
            guard let card else { p.reveal(alpha: alpha, fade: true); return }
            Flyer.fly(image, from: card, to: { [weak p] in p?.frame }, radius: 6) { [weak p] in p?.reveal(alpha: alpha, fade: false) }
        }
    }

    /// «Править»: закреп прячется, пока открыт редактор. Правка встаёт на его место — в его масштабе и прозрачности;
    /// обрезка в редакторе сдвигает закреп так же, как рамку снимка.
    private func edit(_ p: PinPanel) {
        let shot = p.shot
        let saved = (frame: p.frame, zoom: p.currentZoom, alpha: p.alphaValue)
        p.hiddenForEdit = true
        p.orderOut(nil)
        onEdit(shot, { [weak self, weak p] edited in
            guard let self else { return }
            let frame = p?.frame ?? saved.frame, zoom = p?.currentZoom ?? saved.zoom
            p?.close()
            let natural = PinPanel.naturalSize(of: edited)
            let dx = edited.rect.minX - shot.rect.minX, top = shot.rect.maxY - edited.rect.maxY
            let size = NSSize(width: natural.width * zoom, height: natural.height * zoom)
            let f = NSRect(x: frame.minX + dx * zoom, y: frame.maxY - top * zoom - size.height, width: size.width, height: size.height)
            self.present(PinPanel(shot: edited, frame: f, zoom: zoom), alpha: saved.alpha, from: nil)
        }, { [weak self, weak p] in
            guard let self, let p, p.hiddenForEdit, self.pins.contains(where: { $0 === p }) else { return }
            p.hiddenForEdit = false
            p.orderFrontRegardless()
        })
    }

    func closeAll() { pins.forEach { $0.close() }; pins = [] }
    var debugWindowNumber: Int { pins.last?.windowNumber ?? 0 }

    func debugClick(log: os.Logger) {
        guard let p = pins.last else { log.notice("pin: нет"); return }
        let c = NSPoint(x: p.frame.width / 2, y: p.frame.height / 2)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard events.count == 2 else { return }
        // Нажатие ждёт отпускания из очереди событий — отпускание кладём туда заранее.
        NSApp.postEvent(events[1], atStart: false)
        p.sendEvent(events[0])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            log.notice("pin: видим=\(p.isVisible) на экране=\(p.isOnActiveSpace) уровень=\(p.level.rawValue) рамка=\(Int(p.frame.minX)),\(Int(p.frame.minY)) \(Int(p.frame.width))×\(Int(p.frame.height)) активный=\(p.isKeyWindow) закрепов=\(self.pins.count)")
        }
    }
}

/// Пункты меню закрепа.
struct PinActions {
    var copy: () -> Void
    var save: () -> Void
    var edit: () -> Void
    var recognize: () -> Void
}

final class PinPanel: NSPanel {
    nonisolated deinit {}
    let shot: Shot
    var onClose: () -> Void = {}
    var menuActions: PinActions?
    /// Спрятан, пока снимок правят в редакторе.
    var hiddenForEdit = false
    /// Натуральный размер снимка в точках; масштаб — во сколько раз окно больше него.
    private let base: NSSize
    private let minZoom: CGFloat
    private let maxZoom: CGFloat
    private let pinView = PinView()

    static func naturalSize(of shot: Shot) -> NSSize {
        NSSize(width: CGFloat(shot.image.width) / shot.scale, height: CGFloat(shot.image.height) / shot.scale)
    }

    /// `zoom` — с каким масштабом закреп появляется (вписанный в экран — меньше 1).
    init(shot: Shot, frame: NSRect, zoom: CGFloat) {
        self.shot = shot
        base = Self.naturalSize(of: shot)
        minZoom = min(0.15, zoom)
        // Окно не больше 10 000 pt по стороне.
        maxZoom = max(min(6, 10000 / max(base.width, base.height, 1)), zoom)
        // Без .resizable: тянуть за край — растягивать картинку без пропорций.
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        // Активным становится только по щелчку без сдвига (см. PinView.mouseDown): сдвинутый закреп не забирает клавиши.
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pinView.owner = self
        contentView = pinView
    }

    override var canBecomeKey: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        pinView.updateBorder()
    }

    override func resignKey() {
        super.resignKey()
        pinView.updateBorder()
    }

    override func close() {
        super.close()
        onClose()
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { close(); return }
        // ⌘C и в русской раскладке: там без модификаторов «с», поэтому ещё и по коду клавиши.
        let plain = e.charactersIgnoringModifiers ?? ""
        if e.modifierFlags.contains(.command),
           e.characters == "c" || plain == "c" || (!plain.allSatisfy(\.isASCII) && e.keyCode == 8) {
            menuActions?.copy()
            return
        }
        super.keyDown(with: e)
    }

    /// Картинка для слоя: снимок как есть, а очень длинный — уменьшенная копия (у Core Animation предел текстуры).
    /// `ready` получает то, что показано, — с ним и летит снимок.
    func prepare(_ ready: @escaping (CGImage) -> Void) {
        let image = shot.image
        guard max(image.width, image.height) > Int(Preview.maxSide) else {
            pinView.image = image
            ready(image)
            return
        }
        let box = UncheckedImage(image)
        Task { [weak self] in
            let small = await Task.detached(priority: .userInitiated) {
                Preview.limited(box.image, maxSide: Preview.maxSide).map(UncheckedImage.init)
            }.value
            guard let self else { return }
            let shown = small?.image ?? image
            self.pinView.image = shown
            ready(shown)
        }
    }

    /// Появиться: прозрачность `alpha` и короткое кольцо цветом «Снимков» — видно, что закреп встал, даже поверх тех же пикселей.
    func reveal(alpha: CGFloat, fade: Bool) {
        if fade {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                animator().alphaValue = alpha
            }
        } else {
            alphaValue = alpha
        }
        pinView.ring()
    }

    var currentZoom: CGFloat { frame.width / base.width }

    /// Масштаб вокруг курсора.
    func setZoom(_ z: CGFloat, around p: NSPoint) {
        let nz = min(max(z, minZoom), maxZoom)
        let f = frame
        let size = NSSize(width: base.width * nz, height: base.height * nz)
        let rx = (p.x - f.minX) / f.width, ry = (p.y - f.minY) / f.height
        setFrame(NSRect(x: p.x - size.width * rx, y: p.y - size.height * ry, width: size.width, height: size.height), display: true)
    }

    /// «Натуральный размер» (у очень длинного снимка — сколько позволяет предел окна).
    func actualSize() { setZoom(min(1, maxZoom), around: NSPoint(x: frame.midX, y: frame.midY)) }
}

final class PinView: NSView {
    nonisolated deinit {}
    weak var owner: PinPanel?
    private let border = PinBorder()
    private let closeButton: PinCloseButton
    private var showClose: Task<Void, Never>?
    private var ringTask: Task<Void, Never>?
    private var ringOn = false

    var image: CGImage? {
        didSet { layer?.contents = image }
    }

    init() {
        closeButton = PinCloseButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Закрыть"))!,
                                     target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.contentsGravity = .resize
        border.frame = bounds
        border.autoresizingMask = [.width, .height]
        addSubview(border)
        closeButton.target = self
        closeButton.action = #selector(closePin)
        closeButton.isBordered = false
        closeButton.contentTintColor = .white
        closeButton.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
        closeButton.wantsLayer = true
        closeButton.layer?.shadowOpacity = 0.6
        closeButton.layer?.shadowRadius = 3
        closeButton.frame = NSRect(x: 6, y: bounds.height - 30, width: 24, height: 24)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        closeButton.isHidden = true
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Крестик

    /// Крестик — только у закрепа не меньше 72×56 (у мелкого он закрыл бы середину, и щелчок закрывал бы закреп)
    /// и не сразу, а через 0,35 с наведения. Двойной щелчок не закрывает: его легко сделать нечаянно.
    private var closeFits: Bool { bounds.width >= 72 && bounds.height >= 56 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with e: NSEvent) { scheduleClose() }
    override func mouseExited(with e: NSEvent) { hideClose() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !closeFits { closeButton.isHidden = true }
    }

    private func scheduleClose() {
        showClose?.cancel()
        showClose = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.closeFits, NSEvent.pressedMouseButtons == 0,
                  let w = self.window, w.isVisible, NSMouseInRect(NSEvent.mouseLocation, w.frame, false) else { return }
            self.closeButton.isHidden = false
        }
    }

    func hideClose() {
        showClose?.cancel()
        showClose = nil
        closeButton.isHidden = true
    }

    // MARK: Рамка

    /// Акцентная рамка — у активного закрепа и сразу после появления.
    func updateBorder() { border.active = ringOn || window?.isKeyWindow == true }

    func ring() {
        ringOn = true
        updateBorder()
        ringTask?.cancel()
        ringTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            self.ringOn = false
            self.updateBorder()
        }
    }

    // MARK: Мышь

    override func mouseDown(with e: NSEvent) {
        hideClose()
        guard let w = window else { return }
        if e.modifierFlags.contains(.control), let m = menu(for: e) {
            NSMenu.popUpContextMenu(m, with: e, for: self)
            return
        }
        // Щелчок на месте — закреп активный (Esc, ⌘C); протяжка — двигать, фокус не забирать.
        if Self.track(e, in: w) != nil { w.makeKey() }
        scheduleClose()
    }

    /// Ждёт отпускания кнопки. Щелчок на месте — событие отпускания; сдвиг больше 3 pt — окно тянет система
    /// (`performDrag`), результат nil.
    static func track(_ down: NSEvent, in w: NSWindow) -> NSEvent? {
        let start = down.locationInWindow
        while let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { return e }
            if max(abs(e.locationInWindow.x - start.x), abs(e.locationInWindow.y - start.y)) > 3 {
                w.performDrag(with: down)
                return nil
            }
        }
        return nil
    }

    override func scrollWheel(with e: NSEvent) {
        // Инерция после свайпа не в счёт, шаг за событие ограничен: масштаб и прозрачность меняются плавно, без скачков.
        guard let owner, e.momentumPhase.isEmpty else { return }
        let step = min(max(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.003 : 0.06), -0.06), 0.06)
        if e.modifierFlags.contains(.option) {
            owner.alphaValue = min(max(owner.alphaValue + step * 0.6, 0.2), 1)
        } else {
            owner.setZoom(owner.currentZoom * exp(step), around: NSEvent.mouseLocation)
        }
    }

    override func magnify(with e: NSEvent) {
        guard let owner else { return }
        owner.setZoom(owner.currentZoom * (1 + e.magnification), around: NSEvent.mouseLocation)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: String(localized: "Копировать"), action: #selector(copyShot), keyEquivalent: "").target = self
        m.addItem(withTitle: String(localized: "Сохранить"), action: #selector(saveShot), keyEquivalent: "").target = self
        m.addItem(withTitle: String(localized: "Править"), action: #selector(editShot), keyEquivalent: "").target = self
        m.addItem(withTitle: String(localized: "Распознать текст"), action: #selector(recognize), keyEquivalent: "").target = self
        m.addItem(withTitle: String(localized: "Натуральный размер"), action: #selector(actualSize), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: String(localized: "Закрыть"), action: #selector(closePin), keyEquivalent: "").target = self
        return m
    }

    @objc private func copyShot() { owner?.menuActions?.copy() }
    @objc private func saveShot() { owner?.menuActions?.save() }
    @objc private func editShot() { owner?.menuActions?.edit() }
    @objc private func recognize() { owner?.menuActions?.recognize() }
    @objc private func actualSize() { owner?.actualSize() }
    @objc private func closePin() { owner?.close() }
}

/// Крестик закрепа: щелчок закрывает, а протяжка, начатая на нём, двигает закреп.
private final class PinCloseButton: NSButton {
    nonisolated deinit {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        isHighlighted = true
        let up = PinView.track(e, in: w)
        isHighlighted = false
        guard let up else { (superview as? PinView)?.hideClose(); return }
        if bounds.contains(convert(up.locationInWindow, from: nil)) { sendAction(action, to: target) }
    }
}

/// Рамка поверх снимка. В покое — чёрная и белая линии по 35 % (видна на любом фоне), у активного — акцентная 2 pt.
private final class PinBorder: NSView {
    nonisolated deinit {}
    private let inner = CALayer()
    var active = false {
        didSet { if active != oldValue { update() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        inner.cornerRadius = 5
        layer?.addSublayer(inner)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inner.frame = CGRect(origin: .zero, size: newSize).insetBy(dx: 1, dy: 1)
        CATransaction.commit()
    }

    private func update() {
        layer?.borderWidth = active ? 2 : 1
        layer?.borderColor = active ? NSColor(Palette.accent).cgColor : NSColor.black.withAlphaComponent(0.35).cgColor
        inner.borderWidth = active ? 0 : 1
        inner.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
    }
}

/// Текст и QR-коды на снимке (Vision, на устройстве).
enum Recognizer {
    struct Found: Sendable {
        var text: String
        var codes: [String]
    }

    static func run(_ image: CGImage) async -> Found {
        let box = UncheckedImage(image)
        return await Task.detached(priority: .userInitiated) {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.recognitionLanguages = ["ru-RU", "en-US"]
            let codes = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: box.image, options: [:])
            try? handler.perform([text, codes])
            let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
            return Found(text: lines.joined(separator: "\n"), codes: payloads)
        }.value
    }
}

nonisolated struct UncheckedImage: @unchecked Sendable {
    let image: CGImage
    init(_ i: CGImage) { image = i }
}
