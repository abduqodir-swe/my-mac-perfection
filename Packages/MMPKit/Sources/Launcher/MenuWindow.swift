import AppKit
import Core
import SwiftUI

private final class MenuPanel: NSPanel {
    nonisolated deinit {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Окно меню: на весь экран под курсором, поверх Dock; фон — размытый рабочий стол.
/// Открывается вслед за пальцами (ход жеста) или пружиной (сочетание клавиш).
final class MenuWindow {
    nonisolated deinit {}
    let model = MenuModel()
    private var panel: MenuPanel?
    private var blur: NSVisualEffectView?
    private var monitors: [Any] = []
    private var scrollAccum: CGFloat = 0
    private var scrollTurned = false
    private var lastWheel: CFTimeInterval = 0
    private var animation: Task<Void, Never>?
    /// Пока модуль включён, следим за папками приложений: при открытии меню их заново не обходим.
    private let folders = AppFolderWatcher()
    private var launchObserver: NSObjectProtocol?
    private var activateObserver: NSObjectProtocol?
    private(set) var visible = false
    var onVisibility: (Bool) -> Void = { _ in }

    init() {
        model.onClose = { [weak self] in self?.close() }
        folders.onChange = { [weak self] in self?.model.refresh() }
    }

    /// Модуль включили: следить за папками и запусками приложений (для «Недавних» и поиска).
    func startWatching() {
        folders.start()
        guard launchObserver == nil else { return }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            let path = app?.bundleURL?.resolvingSymlinksInPath().path
            MainActor.assumeIsolated { self?.model.noteLaunched(bundleID: bid, path: path) }
        }
        // Открыли уже запущенное (из Dock, Spotlight) — дата открытия тоже обновится.
        activateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            let path = app?.bundleURL?.resolvingSymlinksInPath().path
            MainActor.assumeIsolated { self?.model.noteLaunched(bundleID: bid, path: path) }
        }
    }

    func stopWatching() {
        folders.stop()
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
        if let activateObserver { NSWorkspace.shared.notificationCenter.removeObserver(activateObserver) }
        activateObserver = nil
    }

    // MARK: Показ

    /// interactive — открытие ведёт жест: окно появляется с нулевым ходом, дальше `setReveal`.
    func show(interactive: Bool = false) {
        guard let screen = NSScreen.underMouse ?? NSScreen.main else { return }
        let p = panel ?? makePanel()
        panel = p
        p.setFrame(screen.frame, display: false)
        model.size = screen.frame.size
        if !visible {
            // Список — из кеша сразу (папки сторожит наблюдатель), в фоне — только даты недавно запущенных.
            // Появилась папка приложений, которой раньше не было, — следим и за ней и обходим заново.
            if folders.missesRoots {
                folders.stop()
                folders.start()
                model.refresh()
            }
            model.reload()
            // Наблюдатель не запустился — по старинке обходим папки при каждом открытии.
            if !folders.running { model.refresh() }
            model.query = ""
            model.openFolder = nil
            model.launching = nil
            model.page = 0
            model.opens += 1
            model.reveal = 0
            blur?.alphaValue = 0
        }
        visible = true
        onVisibility(true)
        p.orderFrontRegardless()
        p.makeKey()
        installMonitors()
        if !interactive { animate(to: 1, duration: 0.32) }
    }

    func setReveal(_ r: Double) {
        animation?.cancel()
        model.reveal = min(max(r, 0), 1)
        blur?.alphaValue = model.reveal
    }

    /// Довести открытие до конца или отменить.
    func settle(open: Bool) {
        if open { animate(to: 1, duration: 0.22) } else { close() }
    }

    func close() {
        guard visible else { return }
        visible = false
        onVisibility(false)
        removeMonitors()
        animate(to: 0, duration: 0.22) { [weak self] in
            guard let self, !self.visible else { return }
            self.panel?.orderOut(nil)
        }
    }

    func toggle() { visible ? close() : show() }

    /// Плавно довести ход: блюр фона — слоем AppKit, значки — SwiftUI; одним циклом, чтобы шли вместе.
    private func animate(to target: Double, duration: Double, done: (() -> Void)? = nil) {
        animation?.cancel()
        let from = model.reveal
        let start = CACurrentMediaTime()
        animation = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let x = min((CACurrentMediaTime() - start) / duration, 1)
                // Мягкое торможение в конце.
                let e = 1 - pow(1 - x, 3)
                self.model.reveal = from + (target - from) * e
                self.blur?.alphaValue = self.model.reveal
                if x >= 1 {
                    done?()
                    return
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func makePanel() -> MenuPanel {
        let p = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        // Поверх Dock, как старое меню.
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        let root = NSView()
        let fx = NSVisualEffectView()
        fx.material = .fullScreenUI
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.alphaValue = 0
        fx.autoresizingMask = [.width, .height]
        root.addSubview(fx)
        let host = NSHostingView(rootView: MenuView(model: model))
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        p.contentView = root
        fx.frame = root.bounds
        host.frame = root.bounds
        blur = fx
        return p
    }

    // MARK: Клавиши и листание

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self, self.visible else { return e }
            switch e.keyCode {
            case 53:
                if self.model.openFolder != nil { withAnimation(.folderClose) { self.model.openFolder = nil } }
                else if !self.model.query.isEmpty { self.model.query = "" } else { self.close() }
                return nil
            case 36, 76:
                if let first = self.model.results.first { self.model.launch(first.id); return nil }
                return e
            // С открытой папкой стрелки — её полю имени (переименование), страницы не листаем.
            case 123 where self.model.query.isEmpty && self.model.openFolder == nil: self.model.turn(-1); return nil
            case 124 where self.model.query.isEmpty && self.model.openFolder == nil: self.model.turn(1); return nil
            default: return e
            }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            guard let self, self.visible, self.model.query.isEmpty, self.model.openFolder == nil else { return e }
            // Трекпад: одно смахивание — одна страница (инерцию не считаем). Колесо мыши — щелчок колеса на страницу.
            let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? -e.scrollingDeltaX : -e.scrollingDeltaY
            if e.hasPreciseScrollingDeltas {
                if e.phase == .began { self.scrollAccum = 0; self.scrollTurned = false }
                guard e.momentumPhase == [] else { return nil }
                self.scrollAccum += d
                if !self.scrollTurned, abs(self.scrollAccum) > 50 {
                    self.scrollTurned = true
                    self.model.turn(self.scrollAccum > 0 ? 1 : -1)
                }
            } else if d != 0, CACurrentMediaTime() - self.lastWheel > 0.3 {
                self.lastWheel = CACurrentMediaTime()
                self.model.turn(d > 0 ? 1 : -1)
            }
            return nil
        }) { monitors.append(m) }
    }

    private func removeMonitors() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
    }

    var windowNumber: Int { panel?.windowNumber ?? 0 }
}
