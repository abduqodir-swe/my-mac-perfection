import AppKit
import Core
import SwiftUI
import os

/// Панель острова: никогда не становится ключевой, чтобы не отнимать фокус.
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Остров на одном экране: прозрачное окно фиксированного размера над вырезом.
final class IslandWindow {
    let id: CGDirectDisplayID
    let model: IslandModel
    let panel: IslandPanel
    private var hideWork: DispatchWorkItem?

    /// Окно с запасом под самое большое состояние и тень; анимируется только остров внутри.
    static let size = NSSize(width: 760, height: 280)
    /// Уровень над менюбаром (24), но ниже системных баннеров и Пункта управления (фаза 0).
    static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)

    init(id: CGDirectDisplayID, geometry: IslandGeometry) {
        self.id = id
        model = IslandModel(geometry: geometry)
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: IslandRootView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        place(geometry)
    }

    func place(_ g: IslandGeometry) {
        model.geometry = g
        let frame = NSRect(x: (g.notch.midX - Self.size.width / 2).rounded(), y: g.screenFrame.maxY - Self.size.height,
                           width: Self.size.width, height: Self.size.height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func remove() {
        hideWork?.cancel()
        panel.orderOut(nil)
        panel.close()
    }

    /// Показать содержимое; новое событие сразу заменяет предыдущее.
    func show(_ content: IslandContent, for seconds: TimeInterval) {
        let sameKind: Bool = switch (model.content, content) {
        case (.wings(let a), .wings(let b)):
            a.kind.isEmpty ? a.symbol == b.symbol && a.leading == b.leading : a.kind == b.kind
        default: false
        }
        // То же событие (громкость ещё раз) обновляет значение на месте, новое — проигрывает появление.
        if !sameKind { model.revision += 1 }
        model.content = content
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.model.content = .idle }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Рамка тела острова в глобальных координатах — для наведения.
    var bodyRect: NSRect {
        let g = model.geometry
        let s = model.bodySize
        return NSRect(x: g.notch.midX - s.width / 2, y: g.screenFrame.maxY - s.height, width: s.width, height: s.height)
    }

    /// Курсор над островом: окно ловит мышь только там, в остальном клики проходят насквозь.
    func track(_ p: NSPoint) {
        guard model.geometry.hasNotch else {
            panel.ignoresMouseEvents = true
            return
        }
        // Зона наведения в покое — сам вырез, чуть шире; в раскрытом — тело острова.
        let zone = model.content.isIdle && !model.hovering
            ? model.geometry.notch.insetBy(dx: -6, dy: 0)
            : bodyRect.insetBy(dx: -4, dy: -4)
        let inside = zone.contains(p) && p.y <= model.geometry.screenFrame.maxY
        panel.ignoresMouseEvents = !inside
        if inside != model.hovering { model.hovering = inside }
    }
}

/// Острова на всех экранах: заводятся и снимаются по набору экранов.
final class IslandController: ToastPresenter {
    private(set) var windows: [CGDirectDisplayID: IslandWindow] = [:]
    private var observers: [NSObjectProtocol] = []
    private var monitors: [Any] = []
    private let log: Logger
    /// Показывать подтверждения других модулей в острове.
    var routesToasts = true

    init(log: Logger) { self.log = log }

    func start() {
        sync("старт")
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync("экраны изменились") }
        })
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync("пробуждение") }
            })
        }
        // Слежение за мышью без опроса: глобальный монитор (курсор над чужими окнами)
        // и локальный (над нашим островом). Для событий мыши разрешения не нужны.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.trackMouse() }
            return e
        }) { monitors.append(l) }
        Toasts.shared.presenter = self
    }

    func stop() {
        if Toasts.shared.presenter === self { Toasts.shared.presenter = nil }
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        windows.values.forEach { $0.remove() }
        windows = [:]
    }

    /// Привести набор окон к текущему набору экранов.
    func sync(_ reason: String) {
        let screens = Dictionary(NSScreen.screens.map { ($0.displayID, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, w) in windows where screens[id] == nil {
            w.remove()
            windows[id] = nil
        }
        for (id, s) in screens {
            let g = IslandGeometry(screen: s)
            if let w = windows[id] {
                if w.model.geometry != g { w.place(g) }
            } else {
                windows[id] = IslandWindow(id: id, geometry: g)
            }
        }
        let summary = windows.values.map { "\($0.model.geometry.hasNotch ? "челка" : "без челки") \(Int($0.model.notch.width))×\(Int($0.model.notch.height))" }
        log.info("Острова (\(reason, privacy: .public)): \(summary.joined(separator: ", "), privacy: .public)")
    }

    private func trackMouse() {
        let p = NSEvent.mouseLocation
        for w in windows.values { w.track(p) }
    }

    /// Остров на экране под курсором (или на главном).
    func window(for screen: NSScreen? = nil) -> IslandWindow? {
        let s = screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        return s.flatMap { windows[$0.displayID] }
    }

    func show(_ content: IslandContent, on screen: NSScreen? = nil, for seconds: TimeInterval = 1.8) {
        window(for: screen)?.show(content, for: seconds)
    }

    // MARK: ToastPresenter

    /// Подтверждения на экране с челкой: короткие — в крылья, длинные — строкой под вырезом.
    /// На экране без челки остаётся обычный тост.
    func present(_ m: ToastMessage, on screen: NSScreen) -> Bool {
        guard routesToasts, let w = windows[screen.displayID], w.model.geometry.hasNotch else { return false }
        if let wings = m.wings {
            w.show(.wings(Wings(symbol: m.symbol, tint: m.tint, leading: wings.leading,
                                trailing: wings.trailing.map(WingValue.text))), for: 1.8)
            return true
        }
        let banner = Banner(symbol: m.symbol, tint: m.tint, text: m.text)
        guard IslandModel.width(m.text, weight: .medium) + 80 <= IslandModel.maxBannerWidth else { return false }
        w.show(.banner(banner), for: 2.2)
        return true
    }
}
