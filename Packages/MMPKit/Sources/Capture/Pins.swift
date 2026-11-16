import AppKit
import Core
import SwiftUI
import Vision
import os

/// Закреплённые снимки: окна поверх остальных, в натуральную величину там, где снимали.
/// Тянуть — за любое место; колесо или щипок — масштаб; ⌥ + колесо — прозрачность; Esc или крестик при наведении — закрыть.
final class PinCenter {
    private var pins: [PinPanel] = []
    var onCopy: (Shot) -> Void = { _ in }
    var onSave: (Shot) -> Void = { _ in }
    var onRecognize: (Shot) -> Void = { _ in }

    func pin(_ shot: Shot) {
        let size = NSSize(width: CGFloat(shot.image.width) / shot.scale, height: CGFloat(shot.image.height) / shot.scale)
        var frame = NSRect(origin: shot.rect.origin, size: size)
        let v = shot.screen.visibleFrame
        if !v.intersects(frame) { frame.origin = NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2) }
        let p = PinPanel(shot: shot, frame: frame)
        p.onClose = { [weak self, weak p] in
            guard let p else { return }
            self?.pins.removeAll { $0 === p }
        }
        p.menuActions = (copy: { [weak self] in self?.onCopy(shot) }, save: { [weak self] in self?.onSave(shot) },
                         recognize: { [weak self] in self?.onRecognize(shot) })
        pins.append(p)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 1
        }
    }

    func closeAll() { pins.forEach { $0.close() }; pins = [] }
    var debugWindowNumber: Int { pins.last?.windowNumber ?? 0 }

    func debugClick(log: os.Logger) {
        guard let p = pins.last else { log.notice("pin: нет"); return }
        let c = NSPoint(x: p.frame.width / 2, y: p.frame.height / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                p.sendEvent(e)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            log.notice("pin: видим=\(p.isVisible) на экране=\(p.isOnActiveSpace) уровень=\(p.level.rawValue) рамка=\(Int(p.frame.minX)),\(Int(p.frame.minY)) \(Int(p.frame.width))×\(Int(p.frame.height)) закрепов=\(self.pins.count)")
        }
    }
}

final class PinPanel: NSPanel {
    let shot: Shot
    var onClose: () -> Void = {}
    var menuActions: (copy: () -> Void, save: () -> Void, recognize: () -> Void)?
    private var zoom: CGFloat = 1
    private let base: NSSize

    init(shot: Shot, frame: NSRect) {
        self.shot = shot
        base = frame.size
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinView(owner: self)
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        view.layer?.contents = shot.image
        view.layer?.contentsGravity = .resize
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        onClose()
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { close() } else if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "c" { menuActions?.copy() } else { super.keyDown(with: e) }
    }

    /// Масштаб вокруг курсора.
    func setZoom(_ z: CGFloat, around p: NSPoint) {
        let nz = min(max(z, 0.15), 6)
        let f = frame
        let size = NSSize(width: base.width * nz, height: base.height * nz)
        let rx = (p.x - f.minX) / f.width, ry = (p.y - f.minY) / f.height
        setFrame(NSRect(x: p.x - size.width * rx, y: p.y - size.height * ry, width: size.width, height: size.height), display: true)
        zoom = nz
    }

    var currentZoom: CGFloat { zoom }
}

final class PinView: NSView {
    weak var owner: PinPanel?

    init(owner: PinPanel) {
        self.owner = owner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Крестик в углу — только при наведении. Двойной щелчок больше не закрывает: его легко сделать нечаянно.
    private lazy var closeButton: NSButton = {
        let b = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Закрыть")!,
                         target: self, action: #selector(closePin))
        b.isBordered = false
        b.contentTintColor = .white
        b.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
        b.wantsLayer = true
        b.layer?.shadowOpacity = 0.6
        b.layer?.shadowRadius = 3
        b.frame = NSRect(x: 6, y: bounds.height - 30, width: 24, height: 24)
        b.autoresizingMask = [.maxXMargin, .minYMargin]
        b.isHidden = true
        addSubview(b)
        return b
    }()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with e: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with e: NSEvent) { closeButton.isHidden = true }

    override func mouseDown(with e: NSEvent) {
        owner?.makeKey()
        super.mouseDown(with: e)
    }

    override func scrollWheel(with e: NSEvent) {
        guard let owner else { return }
        let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 120 : e.scrollingDeltaY / 12
        if e.modifierFlags.contains(.option) {
            owner.alphaValue = min(max(owner.alphaValue + d, 0.2), 1)
        } else {
            owner.setZoom(owner.currentZoom * (1 + d), around: NSEvent.mouseLocation)
        }
    }

    override func magnify(with e: NSEvent) {
        guard let owner else { return }
        owner.setZoom(owner.currentZoom * (1 + e.magnification), around: NSEvent.mouseLocation)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Копировать", action: #selector(copyShot), keyEquivalent: "").target = self
        m.addItem(withTitle: "Сохранить", action: #selector(saveShot), keyEquivalent: "").target = self
        m.addItem(withTitle: "Распознать текст", action: #selector(recognize), keyEquivalent: "").target = self
        m.addItem(withTitle: "Натуральный размер", action: #selector(actualSize), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Закрыть", action: #selector(closePin), keyEquivalent: "").target = self
        return m
    }

    @objc private func copyShot() { owner?.menuActions?.copy() }
    @objc private func saveShot() { owner?.menuActions?.save() }
    @objc private func recognize() { owner?.menuActions?.recognize() }
    @objc private func actualSize() { owner?.setZoom(1, around: NSPoint(x: owner?.frame.midX ?? 0, y: owner?.frame.midY ?? 0)) }
    @objc private func closePin() { owner?.close() }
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
