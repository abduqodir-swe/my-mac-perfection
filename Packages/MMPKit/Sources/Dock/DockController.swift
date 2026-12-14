import AppKit
import ApplicationServices
import Core
import Observation
import SwiftUI
import os

/// Окно Dock у нижнего края главного экрана: прозрачная панель на уровне системного Dock. Мышь она ловит,
/// только пока указатель над полосой, — остальное время щелчки проходят к окнам под ней.
final class DockController: DockActions {
    let model = DockModel()
    var log: Logger?

    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var hideWork: DispatchWorkItem?
    private var menuOpen = false
    private var pollTimer: Timer?
    private lazy var card = DockCardController(model: model)
    /// Виджеты, которым уже сказали «тебя видно».
    private var watching = Set<String>()

    // MARK: Запуск и остановка

    func start() {
        let p = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = true
        let host = FirstMouseHost(rootView: DockView(model: model, actions: self))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        layout()
        p.orderFrontRegardless()

        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                  NSWorkspace.didUnhideApplicationNotification] {
            observers.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            })
        }
        observers.append(ws.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let path = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.standardizedFileURL.path
            MainActor.assumeIsolated { if let path { self?.model.willLaunch(path) } }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let path = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.standardizedFileURL.path
            MainActor.assumeIsolated { if let path { self?.model.didLaunch(path) } }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpen = true }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.menuOpen = false
                self?.track(NSEvent.mouseLocation)
            }
        })

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.track(NSEvent.mouseLocation) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.track(NSEvent.mouseLocation) }
            return e
        }) { monitors.append(l) }

        card.onClose = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { self.track(NSEvent.mouseLocation) }
        }
        observeWidgets()
        refreshRunning()
        pollSlow()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollSlow() }
        }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let ws = NSWorkspace.shared.notificationCenter
        for o in observers { ws.removeObserver(o); NotificationCenter.default.removeObserver(o) }
        observers = []
        pollTimer?.invalidate()
        pollTimer = nil
        hideWork?.cancel()
        card.close(animated: false)
        for id in watching { DockCatalog.widget(id)?.watch?(false) }
        watching = []
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: Геометрия

    private var screen: NSScreen? { NSScreen.screens.first }

    /// Панель во всю ширину главного экрана, высотой с увеличенные значки и подпись над ними.
    func layout() {
        guard let panel, let screen else { return }
        let f = screen.frame
        let h = model.magnified + 2 * model.padV + DockModel.bottomGap + DockModel.labelRoom
        panel.setFrame(NSRect(x: f.minX, y: f.minY, width: f.width, height: h), display: true)
    }

    /// Полоса на экране (в координатах экрана); expanded — с местом под увеличенные значки.
    private func barRect(expanded: Bool) -> NSRect {
        guard let screen else { return .zero }
        let f = screen.frame
        let w = max(model.baseWidth, model.currentWidth)
        let h = expanded ? model.magnified + 2 * model.padV + 6 : model.barHeight
        return NSRect(x: f.midX - w / 2, y: f.minY + DockModel.bottomGap, width: w, height: h)
    }

    // MARK: Указатель

    private func track(_ p: NSPoint) {
        guard let panel, let screen else { return }
        let f = screen.frame
        let dragging = model.drag != nil

        if model.autohide, !model.shown {
            let bar = barRect(expanded: false)
            if p.y <= f.minY + 1.5, p.x >= bar.minX - 40, p.x <= bar.maxX + 40, f.contains(NSPoint(x: p.x, y: p.y + 1)) {
                hideWork?.cancel()
                model.shown = true
            }
        }

        let rect = barRect(expanded: model.mouseX != nil || dragging)
            .insetBy(dx: -2, dy: 0)
            .union(NSRect(x: barRect(expanded: false).minX, y: f.minY, width: barRect(expanded: false).width, height: DockModel.bottomGap))
        let inside = model.shown && (rect.contains(p) || dragging)

        if inside {
            let x = p.x - (f.midX - model.baseWidth / 2)
            if model.mouseX == nil {
                withAnimation(.easeOut(duration: 0.12)) { model.mouseX = x }
            } else {
                model.mouseX = x
            }
        } else if model.mouseX != nil, !menuOpen {
            withAnimation(.easeOut(duration: 0.2)) { model.mouseX = nil }
        }
        panel.ignoresMouseEvents = !inside && !menuOpen

        if model.autohide, model.shown, !inside, !menuOpen, model.cardOpen == nil {
            if hideWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hideWork = nil
                    if self.model.mouseX == nil, !self.menuOpen, self.model.cardOpen == nil { self.model.shown = false }
                }
                hideWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
            }
        } else if inside {
            hideWork?.cancel()
            hideWork = nil
        }
    }

    // MARK: Состояние приложений, значков, корзины

    private func refreshRunning() {
        model.setRunning(NSWorkspace.shared.runningApplications)
        DispatchQueue.main.async { [weak self] in self?.layoutIfWidthChanged() }
    }

    private func layoutIfWidthChanged() { track(NSEvent.mouseLocation) }

    /// Раз в 3 с: метки на значках (из системного Dock через Универсальный доступ) и полна ли корзина.
    private func pollSlow() {
        model.setBadges(Self.systemBadges())
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) ?? []
        model.setTrashFull(trash.contains { $0 != ".DS_Store" && $0 != ".localized" })
    }

    /// Метки непрочитанного, которые приложения ставят на свой значок: системный Dock (спрятанный)
    /// продолжает их получать и отдаёт через Универсальный доступ — AXStatusLabel у элемента с AXURL.
    static func systemBadges() -> [String: String] {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var out: [String: String] = [:]
        for list in children(app) {
            for el in children(list) {
                var label: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, "AXStatusLabel" as CFString, &label) == .success,
                      let s = label as? String, !s.isEmpty else { continue }
                var url: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, "AXURL" as CFString, &url) == .success,
                      let u = url as? URL else { continue }
                var path = u.standardizedFileURL.path
                if path.hasSuffix("/") { path.removeLast() }
                out[path] = s
            }
        }
        return out
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return v as? [AXUIElement] ?? []
    }

    // MARK: Виджеты

    /// Какие из выбранных виджетов сейчас доступны; следит за реестрами и выбором и пересчитывает.
    private func observeWidgets() {
        let ids = withObservationTracking {
            _ = DockExtras.shared.widgets.count
            _ = IslandExtras.shared.widgets.count
            return model.widgetIDs.filter { DockCatalog.widget($0) != nil }
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.observeWidgets() }
        }
        guard panel != nil else { return }
        // Не помещается по ширине экрана — последние выбранные ждут (позже — страницы и стопка).
        var fit = ids
        let limit = (screen?.frame.width ?? 1400) - 24
        let saved = model.shownWidgets
        model.shownWidgets = fit
        while !fit.isEmpty, model.baseWidth > limit {
            fit.removeLast()
            model.shownWidgets = fit
        }
        model.shownWidgets = saved
        model.overflowWidgets = Array(ids.dropFirst(fit.count))
        if fit != model.shownWidgets {
            withAnimation(.spring(duration: 0.3)) { model.shownWidgets = fit }
        }
        let now = Set(fit)
        for id in now.subtracting(watching) { DockCatalog.widget(id)?.watch?(true) }
        for id in watching.subtracting(now) { DockCatalog.widget(id)?.watch?(false) }
        watching = now
        DispatchQueue.main.async { [weak self] in self?.track(NSEvent.mouseLocation) }
    }

    func widgetTap(_ id: String) {
        guard let w = DockCatalog.widget(id) else { return }
        if model.cardOpen == id { card.close(); return }
        if let j = card.justClosed, j.id == id, Date().timeIntervalSince(j.at) < 0.4 { return }
        if let tap = w.tap { tap() } else { openCard(w) }
    }

    func widgetHold(_ id: String) {
        guard let w = DockCatalog.widget(id), model.cardOpen != id else { return }
        openCard(w)
    }

    private func openCard(_ w: DockExtras.Widget) {
        guard w.card != nil, let panel else { return }
        hideWork?.cancel()
        hideWork = nil
        card.open(w, from: panel)
    }

    // MARK: DockActions

    func open(_ item: DockModel.Item) {
        switch item.kind {
        case .trash:
            NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
        case .app(let url):
            if !item.running { model.willLaunch(item.id) }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [log] _, err in
                if let err { log?.error("dock: не открылось \(url.lastPathComponent, privacy: .public): \(err.localizedDescription, privacy: .public)") }
            }
        }
    }

    func drop(_ urls: [URL], on item: DockModel.Item) {
        switch item.kind {
        case .trash:
            for u in urls { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
            pollSlow()
        case .app(let app):
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: cfg)
        }
    }

    func hide(_ item: DockModel.Item) { model.runningApp(item.id)?.hide() }

    func quit(_ item: DockModel.Item) { model.runningApp(item.id)?.terminate() }

    func reveal(_ item: DockModel.Item) {
        if let u = item.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    /// Очистка — через Finder: он сам спросит подтверждение, как при «Очистить корзину» в его меню.
    func emptyTrash() {
        Task { [weak self] in
            await Task.detached {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
                try? p.run()
                p.waitUntilExit()
            }.value
            self?.pollSlow()
        }
    }

    func dragEnded(_ item: DockModel.Item) {
        let remove = model.dragRemove
        withAnimation(.spring(duration: 0.3)) {
            if remove { model.unpin(item.id) }
            model.drag = nil
            model.dragRemove = false
        }
        if remove { NSSound(named: "Pop")?.play() }
        track(NSEvent.mouseLocation)
    }
}

/// Панель Dock: не становится главным окном и не активирует приложение.
private final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Первый щелчок по неактивной панели сразу срабатывает, без «щелчка для фокуса».
private final class FirstMouseHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
