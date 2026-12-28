import AppKit
import ApplicationServices
import Core
import Darwin
import Observation
import SwiftUI
import os

/// Окно Dock у нижнего края главного экрана: прозрачная панель на уровне системного Dock. Мышь она ловит,
/// только пока указатель над полосой, — остальное время щелчки проходят к окнам под ней.
final class DockController: DockActions {
    nonisolated deinit {}
    let model = DockModel()
    var log: Logger?

    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var hideWork: DispatchWorkItem?
    private var menuOpen = false
    private var distObservers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var ticks = 0
    private let systemWatch = SystemDockWatch()
    private lazy var card = DockCardController(model: model)
    /// Виджеты, которым уже сказали «тебя видно», и их выключатели. Выключатель запомнен:
    /// модуль, убравший виджет, его из каталога уже убрал, а замеры выключить всё равно надо.
    private var watching: [String: (Bool) -> Void] = [:]
    /// Поколение слежки за виджетами: устаревший отклик слежку второй раз не ставит.
    private var widgetGen = 0
    /// Рамки экранов: край проверяется на каждое движение мыши, без запроса списка экранов.
    private var screenFrames: [NSRect] = []
    /// Экраны спят, сеанс неактивен, экран заблокирован.
    private var asleep = false
    private var sessionOff = false
    private var locked = false
    /// Когда последний раз перечитывали состояние сеанса по движению мыши (пока Док неактивен).
    private var activeCheckedAt = Date.distantPast
    /// Счётчик тиков опроса для перепроверки состояния сеанса (раз в минуту).
    private var stateTicks = 0
    /// Отложенное выключение замеров после того, как Док спрятался.
    private var unwatchWork: DispatchWorkItem?
    /// Док спрятан дольше 30 с — замеры у виджетов полосы выключены.
    private var unwatchDue = false

    // MARK: Запуск и остановка

    func start() {
        // Состояние сеанса — с чистого листа, дальше читаем настоящее.
        asleep = false
        sessionOff = false
        locked = false
        model.active = true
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
        DockExtras.shared.ownDockActive = true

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
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let path = app?.bundleURL?.standardizedFileURL.path
            let pid = app?.activationPolicy == .regular ? app?.processIdentifier : nil
            MainActor.assumeIsolated {
                if let path { self?.model.didLaunch(path) }
                if let pid { self?.observeMinimized(pid) }
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { if let pid { self?.appQuit(pid) } }
        })
        // Сон экранов, смена пользователя, блокировка: опросы и замеры виджетов замирают.
        for (n, v) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.asleep = v; self?.updateActive() }
            })
        }
        for (n, v) in [(NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            observers.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sessionOff = v; self?.updateActive() }
            })
        }
        let dist = DistributedNotificationCenter.default()
        for (n, v) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distObservers.append(dist.addObserver(forName: Notification.Name(n), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.locked = v; self?.updateActive() }
            })
        }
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
            browser?.close()
            browser = nil
            DispatchQueue.main.async { self.track(NSEvent.mouseLocation) }
        }
        systemWatch.onChange = { [weak self] in self?.yield($0) }
        systemWatch.start()
        trackWidgets()
        updateWidgets()
        refreshRunning()
        watchTrash()
        syncMiniObservers()
        pollSlow()
        startPolling()
        refreshActive()
    }

    /// Раз в 5 с (с допуском, чтобы система объединяла пробуждения): метки на значках, запись о системном Dock.
    /// Неактивен — раз в 30 с, только перепроверить состояние сеанса.
    private func startPolling() {
        pollTimer?.invalidate()
        let idle = !model.active
        let t = Timer.scheduledTimer(withTimeInterval: idle ? 30 : 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = idle ? 5 : 1
        pollTimer = t
    }

    private func tick() {
        guard model.active else { SystemDock.ensureRecord(); refreshActive(); return }
        // Раз в минуту — перепроверить сеанс: событие о блокировке тоже бывает пропущено.
        stateTicks &+= 1
        if stateTicks % 12 == 0 {
            refreshActive()
            guard model.active else { return }
        }
        if trashSource == nil { watchTrash() }
        if SystemDock.ensureHidden() { log?.notice("dock: системный Dock снова спрятан — его автоскрытие выключили") }
        // Спрятанный Док не опрашивает другие приложения: обновится, когда покажется.
        guard model.shown else { SystemDock.ensureRecord(); return }
        ticks &+= 1
        syncMiniObservers()
        // Свёрнутые окна приходят событиями; полный проход — раз в минуту, на случай пропущенных.
        pollSlow(minimized: ticks % 12 == 0)
    }

    /// Настоящее состояние, а не по событиям: о разблокировке или возврате сеанса событие может не прийти.
    private func refreshActive() {
        activeCheckedAt = Date()
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        // Ключ kCGSessionOnConsoleKey; нет словаря — считаем, что сеанс наш.
        sessionOff = !((d?["kCGSSessionOnConsoleKey"] as? Bool) ?? true)
        locked = (d?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        updateActive()
    }

    /// Mac уснул, заблокирован или сеанс ушёл в фон — опрос редкий; вернулся — сразу свежие данные.
    private func updateActive() {
        let a = !(asleep || sessionOff || locked)
        guard a != model.active, panel != nil else { return }
        model.active = a
        if a { pollSlow(minimized: true) }
        startPolling()
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let ws = NSWorkspace.shared.notificationCenter
        for o in observers { ws.removeObserver(o); NotificationCenter.default.removeObserver(o) }
        observers = []
        for o in distObservers { DistributedNotificationCenter.default().removeObserver(o) }
        distObservers = []
        pollTimer?.invalidate()
        pollTimer = nil
        hideWork?.cancel()
        miniWork?.cancel()
        unwatchWork?.cancel()
        unwatchWork = nil
        unwatchDue = false
        widgetGen &+= 1
        card.close(animated: false)
        systemWatch.stop()
        model.downloads?.stop()
        downloadsRunning = false
        trashSource?.cancel()
        trashSource = nil
        removeMiniObservers()
        miniOn = false
        DockExtras.shared.ownDockActive = false
        DockExtras.shared.hoveredApp = nil
        for f in watching.values { f(false) }
        watching = [:]
        panel?.orderOut(nil)
        panel = nil
        asleep = false
        sessionOff = false
        locked = false
        model.active = true
    }

    // MARK: Геометрия

    /// Экран Дока: главный или тот, у края которого указатель задержался (режим «где указатель»).
    private var current: NSScreen?
    private var screen: NSScreen? {
        if model.screenMode == .follow, let c = current, NSScreen.screens.contains(c) { return c }
        return NSScreen.screens.first
    }
    /// Указатель у края другого экрана: с какого момента (переезд — после короткой задержки).
    private var edgeVisit: (screen: NSScreen, since: Date)?

    /// Толщина окна Дока: увеличенные значки, поля и место под подпись.
    private var thickness: CGFloat {
        model.magnified + 2 * model.padV + DockModel.bottomGap + (model.vertical ? DockModel.sideLabelRoom : DockModel.labelRoom)
    }

    /// Окно вдоль всей стороны экрана.
    func layout() {
        screenFrames = NSScreen.screens.map(\.frame)
        guard let panel, let screen else { return }
        let f = screen.frame
        let h = thickness
        let r: NSRect = switch model.position {
        case .bottom: NSRect(x: f.minX, y: f.minY, width: f.width, height: h)
        case .left: NSRect(x: f.minX, y: screen.visibleFrame.minY, width: h, height: screen.visibleFrame.height)
        case .right: NSRect(x: f.maxX - h, y: screen.visibleFrame.minY, width: h, height: screen.visibleFrame.height)
        }
        panel.setFrame(r, display: true)
        syncExplorer()
        DispatchQueue.main.async { [weak self] in self?.updateWidgets() }
    }

    /// Середина Дока вдоль стороны: снизу — по ширине экрана, сбоку — по высоте окна (полоса центрируется в нём).
    private var mid: CGFloat {
        guard let screen else { return 0 }
        return model.vertical ? screen.visibleFrame.midY : screen.frame.midX
    }

    /// Полоса на экране (в координатах экрана); expanded — с местом под увеличенные значки.
    private func barRect(expanded: Bool) -> NSRect {
        guard let screen else { return .zero }
        let f = screen.frame
        let len = max(model.baseWidth, model.currentWidth)
        let th = expanded ? model.magnified + 2 * model.padV + 6 : model.barHeight
        let g = DockModel.bottomGap
        return switch model.position {
        case .bottom: NSRect(x: mid - len / 2, y: f.minY + g, width: len, height: th)
        case .left: NSRect(x: f.minX + g, y: mid - len / 2, width: th, height: len)
        case .right: NSRect(x: f.maxX - g - th, y: mid - len / 2, width: th, height: len)
        }
    }

    /// Указатель упёрся в край экрана со стороны Дока. Только внутри самого экрана: экраны бывают
    /// друг над другом, и точка соседнего экрана не должна считаться краем этого.
    private func atEdge(_ p: NSPoint, of f: NSRect) -> Bool {
        switch model.position {
        case .bottom: p.y >= f.minY && p.y <= f.minY + 1.5 && p.x >= f.minX && p.x < f.maxX
        case .left: p.x >= f.minX && p.x <= f.minX + 1.5 && p.y >= f.minY && p.y < f.maxY
        case .right: p.x <= f.maxX && p.x >= f.maxX - 1.5 && p.y >= f.minY && p.y < f.maxY
        }
    }

    /// Положение указателя вдоль Дока, от начала полосы при обычном размере (сбоку — сверху вниз).
    private func along(_ p: NSPoint) -> CGFloat {
        model.vertical ? (mid + model.baseWidth / 2) - p.y : p.x - (mid - model.baseWidth / 2)
    }

    // MARK: Указатель

    /// Системный Dock на экране (Mission Control) — уходим и не ловим мышь; ушёл — возвращаемся.
    private func yield(_ on: Bool) {
        guard panel != nil else { return }
        log?.notice("dock: системный Dock \(on ? "на экране, наш уступает" : "ушёл, наш вернулся", privacy: .public)")
        if on {
            card.close()
            hideWork?.cancel()
            hideWork = nil
            model.mouseX = nil
            model.drag = nil
            model.dragRemove = false
            model.widgetDrag = nil
            panel?.ignoresMouseEvents = true
            DockExtras.shared.hoveredApp = nil
        }
        model.yielding = on
        if !on { track(NSEvent.mouseLocation) }
    }

    private func track(_ p: NSPoint) {
        guard let panel, !model.yielding else { return }
        if !model.active, Date().timeIntervalSince(activeCheckedAt) > 2 { refreshActive() }
        let dragging = model.drag != nil || model.widgetDrag != nil
        // Указатель далеко от Дока и делать нечего (не наведён, не тащим, прятать не надо) —
        // геометрию на каждое движение мыши по экрану не считаем.
        let hidePending = model.autohide && model.shown && hideWork == nil
            && model.cardOpen == nil && !DockExtras.shared.previewVisible
        if !dragging, !menuOpen, model.mouseX == nil, !hidePending,
           !panel.frame.insetBy(dx: -4, dy: -4).contains(p),
           !screenFrames.contains(where: { atEdge(p, of: $0) }) {
            edgeVisit = nil
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            if DockExtras.shared.hoveredApp != nil { DockExtras.shared.hoveredApp = nil }
            return
        }
        guard let screen else { return }
        let f = screen.frame

        // Переезд на другой экран: указатель задержался у края Дока на другом экране.
        if model.screenMode == .follow, !dragging, model.cardOpen == nil {
            if let other = NSScreen.screens.first(where: { $0 != screen && atEdge(p, of: $0.frame) }) {
                if edgeVisit?.screen != other { edgeVisit = (other, Date()) }
                else if let v = edgeVisit, Date().timeIntervalSince(v.since) > 0.35 {
                    edgeVisit = nil
                    log?.notice("dock: переезд на экран «\(other.localizedName, privacy: .public)»")
                    current = other
                    model.mouseX = nil
                    layout()
                    model.shown = true
                    refreshActive()
                    return
                }
            } else {
                edgeVisit = nil
            }
        }

        let base = barRect(expanded: false)
        if model.autohide, !model.shown, atEdge(p, of: f) {
            let near = model.vertical ? (p.y >= base.minY - 40 && p.y <= base.maxY + 40) : (p.x >= base.minX - 40 && p.x <= base.maxX + 40)
            if near {
                hideWork?.cancel()
                model.shown = true
                refreshActive()
                pollSlow()
            }
        }

        // Полоса и зазор до края экрана.
        var rect = barRect(expanded: model.mouseX != nil || dragging).insetBy(dx: -2, dy: -2)
        switch model.position {
        case .bottom: rect = rect.union(NSRect(x: base.minX, y: f.minY, width: base.width, height: DockModel.bottomGap))
        case .left: rect = rect.union(NSRect(x: f.minX, y: base.minY, width: DockModel.bottomGap, height: base.height))
        case .right: rect = rect.union(NSRect(x: f.maxX - DockModel.bottomGap, y: base.minY, width: DockModel.bottomGap, height: base.height))
        }
        let inside = model.shown && (rect.contains(p) || dragging)

        if inside {
            let x = along(p)
            if model.mouseX == nil {
                withAnimation(.easeOut(duration: 0.12)) { model.mouseX = x }
            } else {
                model.mouseX = x
            }
        } else if model.mouseX != nil, !menuOpen {
            withAnimation(.easeOut(duration: 0.2)) { model.mouseX = nil }
        }
        let ignore = !inside && !menuOpen
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        publishHover(inside: inside)

        let keep = menuOpen || model.cardOpen != nil || DockExtras.shared.previewVisible
        if model.autohide, model.shown, !inside, !keep {
            if hideWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hideWork = nil
                    if self.model.mouseX == nil, !self.menuOpen, self.model.cardOpen == nil, !DockExtras.shared.previewVisible {
                        self.model.shown = false
                    }
                }
                hideWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
            }
        } else if inside || keep {
            hideWork?.cancel()
            hideWork = nil
        }
    }

    /// Значок запущенного приложения под указателем — модулю «Окна» для превью.
    private func publishHover(inside: Bool) {
        var h: DockExtras.HoveredApp?
        if inside, model.drag == nil, let panel, let i = model.hoveredIndex, i < model.slots.count,
           case .app(let item) = model.slots[i], let app = model.runningApp(item.id),
           let r = model.tileFrames[item.id] {
            let frame = NSRect(x: panel.frame.minX + r.minX, y: panel.frame.maxY - r.maxY, width: r.width, height: r.height)
            h = .init(pid: app.processIdentifier, frame: frame, edge: model.edge,
                      band: model.magnified + 2 * model.padV + DockModel.bottomGap)
        }
        if DockExtras.shared.hoveredApp != h { DockExtras.shared.hoveredApp = h }
    }

    // MARK: Состояние приложений, значков, корзины

    private func refreshRunning() {
        model.setRunning(NSWorkspace.shared.runningApplications)
        DispatchQueue.main.async { [weak self] in self?.layoutIfWidthChanged() }
    }

    private func layoutIfWidthChanged() { track(NSEvent.mouseLocation) }

    /// Метки на значках (из системного Dock через Универсальный доступ); корзина — если за ней нельзя следить
    /// событиями; свёрнутые окна — по просьбе. Опрос идёт в фоне: Универсальный доступ у только что
    /// перезапущенного Dock отвечает медленно.
    private var polling = false

    private func pollSlow(minimized: Bool = false) {
        SystemDock.ensureRecord()
        if minimized { pollMinimized() }
        guard !polling else { return }
        polling = true
        let trash = trashSource == nil
        Task {
            let (badges, full) = await Task.detached {
                (Self.systemBadges(), trash ? Optional(Self.trashFull()) : nil)
            }.value
            polling = false
            model.setBadges(badges)
            if let full { model.setTrashFull(full) }
        }
    }

    // MARK: Корзина

    private var trashSource: DispatchSourceFileSystemObject?

    nonisolated private static func trashFull() -> Bool {
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) ?? []
        return trash.contains { $0 != ".DS_Store" && $0 != ".localized" }
    }

    /// Полна ли корзина — перечитать в фоне.
    private func readTrash() {
        Task {
            let full = await Task.detached { Self.trashFull() }.value
            model.setTrashFull(full)
        }
    }

    /// Корзину перечитываем по событиям папки, а не по таймеру. Нет доступа к папке — остаётся опрос
    /// (и попытка поставить слежку заново на каждом тике).
    private func watchTrash() {
        guard trashSource == nil, panel != nil else { return }
        let fd = Darwin.open(NSHomeDirectory() + "/.Trash", O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.trashEvent() } }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        trashSource = s
        readTrash()
    }

    /// Папку корзины удалили или переименовали — дескриптор смотрит на старую; следим за новой.
    private func trashEvent() {
        guard let src = trashSource else { return }
        let ev = src.data
        if ev.contains(.delete) || ev.contains(.rename) {
            src.cancel()
            trashSource = nil
            watchTrash()
            // Не открылась — опрос подхватит; состояние обновим сразу.
            if trashSource == nil { readTrash() }
        } else {
            readTrash()
        }
    }

    /// Метки непрочитанного, которые приложения ставят на свой значок: системный Dock (спрятанный)
    /// продолжает их получать и отдаёт через Универсальный доступ — AXStatusLabel у элемента с AXURL.
    nonisolated static func systemBadges() -> [String: String] {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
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

    // MARK: Проводник

    private var downloadsRunning = false
    /// Прогулка по папкам в открытой карточке. Не «Загрузки» читаются, только пока карточка открыта.
    private(set) var browser: FolderBrowser?

    /// Следить за «Загрузками», пока проводник в Доке: на его значке идёт полоска загрузки. Убрали — закрыть карточку.
    private func syncExplorer() {
        if model.cardOpen == DockModel.explorerID, !model.explorer { card.close() }
        let want = model.explorer && panel != nil
        guard want != downloadsRunning else { return }
        downloadsRunning = want
        if want {
            let f = model.downloads ?? DownloadsFolder(log: log ?? Logger(subsystem: "dock", category: "dock"))
            model.downloads = f
            f.start()
        } else {
            model.downloads?.stop()
        }
    }

    func explorerTap() {
        let id = DockModel.explorerID
        if model.cardOpen == id { card.close(); return }
        if let j = card.justClosed, j.id == id, Date().timeIntervalSince(j.at) < 0.4 { return }
        openExplorer(at: model.explorerHome)
    }

    /// Открыть проводник в этой папке; уже открыт — перейти в неё.
    func openExplorer(at url: URL) {
        let id = DockModel.explorerID
        if model.cardOpen == id, let browser {
            withAnimation(.spring(duration: 0.3, bounce: 0)) { browser.go(to: url) }
            return
        }
        // Прежняя карточка при закрытии останавливает свою прогулку — закрываем до начала новой.
        card.close(animated: false)
        let b = FolderBrowser(start: url, downloads: model.downloads)
        b.onMove = { [weak model] u in model?.explorerPath = u.standardizedFileURL.path }
        model.explorerPath = url.standardizedFileURL.path
        browser = b
        openCard(DockExtras.Widget(
            id: id, title: String(localized: "Проводник"), symbol: "folder.fill", tint: .blue, group: .tools,
            cardSize: CGSize(width: 520, height: 430),
            face: { .init(symbol: "folder.fill", tint: .blue, value: "", label: "") },
            card: { [model] in AnyView(ExplorerCard(browser: b, model: model)) }))
    }

    // MARK: Свёрнутые окна

    /// Свёрнутые окна запущенных приложений — через Универсальный доступ.
    @ObservationIgnored private var miniElements: [String: AXUIElement] = [:]
    /// Последний найденный список (выход приложения убирает его окна без нового прохода).
    private var foundMinis: [FoundMini] = []
    /// Окна, за закрытием которых уже следим.
    private var miniWatched = Set<String>()
    private var miniReading = false
    private var miniAgain = false
    private var miniWork: DispatchWorkItem?
    /// Наблюдатели Универсального доступа: приложение само сообщает, что окно свернули или развернули.
    private var miniObservers: [pid_t: AXObserver] = [:]
    private var miniOn = false

    private func pollMinimized() {
        guard model.showMinimized else { applyMinimized([]); return }
        // Проход уже идёт — повторить сразу после него, а не параллельно.
        if miniReading { miniAgain = true; return }
        miniReading = true
        Task {
            let minis = await Task.detached { Self.readMinimized() }.value
            miniReading = false
            applyMinimized(model.showMinimized ? minis : [])
            if miniAgain {
                miniAgain = false
                pollMinimized()
            }
        }
    }

    private func applyMinimized(_ found: [FoundMini]) {
        foundMinis = found
        miniElements = Dictionary(found.map { ($0.id, $0.el) }, uniquingKeysWith: { a, _ in a })
        // Свёрнутое окно могут закрыть, не разворачивая, — следим и за этим.
        let ids = Set(found.map(\.id))
        miniWatched.formIntersection(ids)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for m in found where !miniWatched.contains(m.id) {
            guard let o = miniObservers[m.pid] else { continue }
            AXUIElementSetMessagingTimeout(m.el, 0.2)
            AXObserverAddNotification(o, m.el, kAXUIElementDestroyedNotification as CFString, ref)
            miniWatched.insert(m.id)
        }
        let list = found.map { DockModel.Mini(id: $0.id, pid: $0.pid, title: $0.title, appPath: $0.path) }
        if list != model.minimized {
            withAnimation(.spring(duration: 0.3)) { model.minimized = list }
            DispatchQueue.main.async { [weak self] in self?.updateWidgets() }
        }
    }

    /// Событие от приложения (окно свернули, развернули, закрыли) — перечитать чуть погодя, пачкой.
    private func minimizedChanged() {
        miniWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.miniWork = nil
            self?.pollMinimized()
        }
        miniWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
    }

    /// Наблюдатели нужны, пока свёрнутые окна показываются и есть Универсальный доступ.
    private func syncMiniObservers() {
        let want = model.showMinimized && (miniOn || AXIsProcessTrusted())
        guard want != miniOn, panel != nil else { return }
        miniOn = want
        if want {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                observeMinimized(app.processIdentifier)
            }
            pollMinimized()
        } else {
            removeMiniObservers()
            applyMinimized([])
        }
    }

    private func observeMinimized(_ pid: pid_t, attempt: Int = 0) {
        guard miniOn, panel != nil, pid != getpid(), miniObservers[pid] == nil else { return }
        let ref = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        Task { [weak self] in
            // Подписка — запросы к приложению; зависшее не должно держать главный поток.
            let box = await Task.detached { Self.makeMiniObserver(pid, ref: ref) }.value
            guard let self, miniOn, panel != nil, miniObservers[pid] == nil,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
            guard let box else {
                // Только что запущенное приложение ещё не отвечает Универсальному доступу — повторить.
                if attempt < 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        self?.observeMinimized(pid, attempt: attempt + 1)
                    }
                }
                return
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(box.observer), .commonModes)
            miniObservers[pid] = box.observer
        }
    }

    nonisolated private static func makeMiniObserver(_ pid: pid_t, ref: UInt) -> MiniObserverBox? {
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<DockController>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.minimizedChanged() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let ptr = UnsafeMutableRawPointer(bitPattern: ref)
        var ok = false
        for n in [kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            let r = AXObserverAddNotification(obs, app, n as CFString, ptr)
            if r == .success || r == .notificationAlreadyRegistered { ok = true }
        }
        return ok ? MiniObserverBox(observer: obs) : nil
    }

    private func removeMiniObservers() {
        for o in miniObservers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        }
        miniObservers = [:]
        miniWatched = []
    }

    /// Приложение завершилось: снять наблюдателя и убрать его свёрнутые окна.
    private func appQuit(_ pid: pid_t) {
        if let o = miniObservers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        }
        if foundMinis.contains(where: { $0.pid == pid }) {
            applyMinimized(foundMinis.filter { $0.pid != pid })
        }
    }

    /// Свёрнутые окна запущенных приложений (в фоне, с коротким таймаутом на приложение).
    nonisolated static func readMinimized() -> [FoundMini] {
        guard AXIsProcessTrusted() else { return [] }
        var out: [FoundMini] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let path = app.bundleURL?.standardizedFileURL.path else { continue }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.2)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v) == .success,
                  let wins = v as? [AXUIElement] else { continue }
            for (n, w) in wins.enumerated() {
                var m: CFTypeRef?
                guard AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success,
                      (m as? Bool) == true else { continue }
                var t: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
                let title = t as? String ?? ""
                let id = "\(app.processIdentifier):\(title.hashValue):\(n)"
                out.append(FoundMini(id: id, pid: app.processIdentifier, title: title, path: path, el: w))
            }
        }
        return out
    }

    func restore(_ mini: DockModel.Mini) {
        if let w = miniElements[mini.id] {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        NSRunningApplication(processIdentifier: mini.pid)?.activate()
        withAnimation(.spring(duration: 0.3)) { model.minimized.removeAll { $0.id == mini.id } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.pollMinimized() }
    }

    nonisolated private static func children(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return v as? [AXUIElement] ?? []
    }

    // MARK: Виджеты

    /// Слежка за реестрами, выбором и показом. Ставится одна: переставляет её только свой же отклик
    /// (по поколению), прямые вызовы пересчёта новых подписок не добавляют.
    private func trackWidgets() {
        widgetGen &+= 1
        let gen = widgetGen
        withObservationTracking {
            _ = DockExtras.shared.widgets.count
            _ = IslandExtras.shared.widgets.count
            _ = (model.overflow, model.page, model.appCount, model.tile, model.pinned, model.widgetIDs, model.explorer)
            _ = (model.shown, model.active, model.cardOpen)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.widgetsChanged(gen) }
        }
    }

    private func widgetsChanged(_ gen: Int) {
        guard gen == widgetGen, panel != nil else { return }
        trackWidgets()
        syncExplorer()
        updateWidgets()
    }

    /// Какие из выбранных виджетов сейчас доступны: раскладка по ширине и замеры.
    private func updateWidgets() {
        guard panel != nil else { return }
        let ids = model.widgetIDs.filter { DockCatalog.widget($0) != nil }
        let inline = model.inlineEntries.filter { ids.contains($0) }
        if inline != model.inlineWidgets { model.inlineWidgets = inline }
        layoutWidgets(ids.filter { !inline.contains($0) })
        syncWatch()
        DispatchQueue.main.async { [weak self] in self?.track(NSEvent.mouseLocation) }
    }

    /// Замеры — только у виджетов на виду: в полосе показанного Дока, в открытой стопке, в открытой карточке.
    /// Спрятался Док — замеры полосы выключаются через 30 с (частые показы не сбрасывают их);
    /// Mac спит или заблокирован — сразу ни у кого.
    private func syncWatch() {
        var want = Set<String>()
        var keep = Set<String>()
        if model.active {
            var row = Set(model.shownWidgets).union(model.inlineWidgets)
            if model.cardOpen == "dock.stack" { row.formUnion(model.overflowWidgets) }
            if model.shown {
                want = row
                unwatchWork?.cancel()
                unwatchWork = nil
                unwatchDue = false
            } else if !unwatchDue {
                keep = row
                if unwatchWork == nil {
                    let w = DispatchWorkItem { [weak self] in
                        guard let self, self.panel != nil else { return }
                        self.unwatchWork = nil
                        self.unwatchDue = true
                        self.syncWatch()
                    }
                    unwatchWork = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
                }
            }
            if let id = model.cardOpen { want.insert(id) }
        } else {
            unwatchWork?.cancel()
            unwatchWork = nil
            unwatchDue = false
        }
        keep.formUnion(want)
        for id in Array(watching.keys) where !keep.contains(id) {
            watching.removeValue(forKey: id)?(false)
        }
        for id in want where watching[id] == nil {
            guard let f = DockCatalog.widget(id)?.watch else { continue }
            f(true)
            watching[id] = f
        }
    }

    /// Сколько виджетов влезает по ширине экрана; остальные — на следующих страницах или в стопке.
    private func layoutWidgets(_ ids: [String]) {
        let m = model
        let limit = (model.vertical ? (screen?.visibleFrame.height ?? 800) : (screen?.frame.width ?? 1400)) - 24
        // Значки без виджетов не помещаются — уменьшаем, как системный Dock. Пробуем размеры
        // без записи в модель: запись запустила бы пересчёт снова.
        var fit = m.baseTile
        while fit > 24, m.barWidth(widgets: 0, control: ids.isEmpty ? nil : CGFloat(fit), tile: fit) > limit { fit -= 1 }
        let newFit = fit >= m.baseTile ? Double.infinity : fit
        if newFit != m.fitTile {
            m.fitTile = newFit
            layout()
        }
        var visible = ids
        var control: DockModel.Control?
        var gaps = 0
        var rest: [String] = []
        if m.barWidth(widgets: ids.count, control: nil) > limit {
            let cw = m.overflow == .pages ? (CGFloat(m.tile) * 0.6).rounded() : CGFloat(m.tile)
            var k = ids.count
            while k > 0, m.barWidth(widgets: k, control: cw) > limit { k -= 1 }
            // Ни один виджет не влез — все в стопке за кнопкой.
            switch k == 0 ? .stack : m.overflow {
            case .pages:
                let pages = Int((Double(ids.count) / Double(k)).rounded(.up))
                let page = min(m.page, pages - 1)
                if page != m.page { m.page = page }
                visible = Array(ids[(page * k)..<min((page + 1) * k, ids.count)])
                gaps = k - visible.count
                control = .pager(pages: pages, page: page)
            case .stack:
                visible = Array(ids.prefix(k))
                rest = Array(ids.dropFirst(k))
                control = .stack(count: rest.count)
            }
        } else if m.page != 0 {
            m.page = 0
        }
        guard visible != m.shownWidgets || control != m.control || gaps != m.placeholders || rest != m.overflowWidgets else { return }
        withAnimation(.spring(duration: 0.3)) {
            m.shownWidgets = visible
            m.control = control
            m.placeholders = gaps
            m.overflowWidgets = rest
        }
        if m.cardOpen == "dock.stack", rest.isEmpty { card.close() }
    }

    /// Кнопка в конце ряда: следующая страница или стопка.
    func controlTap() {
        switch model.control {
        case .pager(let pages, let page):
            withAnimation(.spring(duration: 0.3)) { model.page = (page + 1) % pages }
        case .stack:
            if model.cardOpen == "dock.stack" { card.close(); return }
            if let j = card.justClosed, j.id == "dock.stack", Date().timeIntervalSince(j.at) < 0.4 { return }
            openCard(stackWidget)
        case nil: break
        }
    }

    /// Стопка как карточка: лица лишних виджетов сеткой.
    private var stackWidget: DockExtras.Widget {
        let n = model.overflowWidgets.count
        let rows = (n + 1) / 2
        let w = model.widgetWidth * 2 + 10
        return DockExtras.Widget(
            id: "dock.stack", title: String(localized: "Ещё виджеты"), symbol: "square.stack.fill",
            tint: ModuleColor.dock.color, group: .tools,
            cardSize: CGSize(width: w, height: CGFloat(rows) * CGFloat(model.tile) + CGFloat(max(rows - 1, 0)) * 10 + 22),
            face: { .init(symbol: "square.stack.fill", tint: .secondary, value: "", label: "") },
            card: { [model, unowned self] in AnyView(StackCard(model: model, actions: self)) })
    }

    /// Виджет из стопки брошен на Док: встаёт перед тем виджетом, над которым отпустили.
    func dropFromStack(_ id: String, at p: NSPoint) -> Bool {
        guard let panel, barRect(expanded: true).insetBy(dx: 0, dy: -30).contains(p) else { return false }
        let x = p.x - panel.frame.minX
        let target = model.shownWidgets.first { (model.widgetFrames[$0]?.midX ?? .infinity) > x }
        model.moveWidget(id, before: target ?? model.overflowWidgets.first { $0 != id })
        return true
    }

    /// Виджет из Дока утащен вверх: в стопку (в конец), в страницах — без изменений.
    func widgetDragEnded(_ id: String, to p: NSPoint, up: Bool) {
        defer { withAnimation(.spring(duration: 0.3)) { model.widgetDrag = nil } }
        let inline = model.inlineWidgets.contains(id)
        if up, model.overflow == .stack {
            if inline { model.returnWidgetToGroup(id) }
            model.moveWidget(id, before: nil)
            return
        }
        guard let panel else { return }
        // Точка вдоль Дока в координатах окна (сверху вниз, как рамки значков).
        let pos = model.vertical ? panel.frame.maxY - p.y : p.x - panel.frame.minX
        func mid(_ r: CGRect) -> CGFloat { model.vertical ? r.midY : r.midX }
        func end(_ r: CGRect) -> CGFloat { model.vertical ? r.maxY : r.maxX }

        // Область значков: Finder, закреплённые с виджетами среди них, запущенные незакреплённые.
        var area: [(entry: String?, frame: CGRect)] = []
        for slot in model.slots {
            switch slot {
            case .app(let it):
                if let r = model.tileFrames[it.id] { area.append((it.pinned && it.id != DockModel.finderPath ? it.id : nil, r)) }
            case .widget(let w) where model.inlineWidgets.contains(w):
                if w != id, let r = model.widgetFrames[w] { area.append((DockModel.widgetEntry(w), r)) }
            case .widget, .placeholder, .control, .separator, .explorer, .mini, .trash:
                break
            }
            if case .separator = slot { break }
        }
        let groupStart = (model.shownWidgets.filter { $0 != id }.first.flatMap { model.widgetFrames[$0] } ?? model.widgetFrames["control"])
            .map { model.vertical ? $0.minY : $0.minX }
        let areaEnd = area.last.map { end($0.frame) } ?? 0
        let border = groupStart.map { (areaEnd + $0) / 2 } ?? areaEnd + CGFloat(model.tile)

        if pos < border {
            // Между значками: перед первой закреплённой записью правее точки (Finder всегда первый).
            let before = area.first { $0.entry != nil && mid($0.frame) > pos }?.entry
            let lastPinned = area.last { $0.entry != nil }
            // Правее всех закреплённых (среди запущенных) — в конец закреплённых.
            model.placeWidgetInline(id, before: lastPinned.map { mid($0.frame) > pos } == true ? before : nil)
            return
        }
        if inline { model.returnWidgetToGroup(id) }
        let others = model.shownWidgets.filter { $0 != id }
        let target = others.first { (model.widgetFrames[$0].map(mid) ?? .infinity) > pos }
        if let target { model.moveWidget(id, before: target) } else if let last = others.last,
            let i = model.widgetIDs.firstIndex(of: last) {
            // Дальше всех видимых: сразу после последнего видимого.
            let after = i + 1 < model.widgetIDs.count ? model.widgetIDs[i + 1] : nil
            model.moveWidget(id, before: after == id ? nil : after)
        }
    }

    func removeWidget(_ id: String) { model.toggleWidget(id) }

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
        // Виджет не в полосе (из стопки) или сама стопка — карточка растёт над кнопкой стопки.
        let inRow = model.shownWidgets.contains(w.id) || model.inlineWidgets.contains(w.id) || w.id == DockModel.explorerID
        let anchor = inRow ? w.id : "control"
        card.open(w, from: panel, anchor: anchor)
    }

    // MARK: DockActions

    func open(_ item: DockModel.Item) {
        switch item.kind {
        case .trash:
            NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
        case .app(let url):
            // Активное приложение: действие модуля «Окна» (свернуть, скрыть, перебрать), если оно включено.
            if item.running, let app = model.runningApp(item.id), app.isActive,
               DockExtras.shared.frontClick?(app.processIdentifier) == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.pollMinimized() }
                return
            }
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
            readTrash()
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
            self?.readTrash()
        }
    }

    func dragEnded(_ item: DockModel.Item) { finishDrag { self.model.unpin(item.id) } }

    func explorerDragEnded() { finishDrag { self.model.explorer = false } }

    /// Отпустили значок или папку: далеко от Дока — убрать, иначе встать на место.
    private func finishDrag(remove action: () -> Void) {
        let remove = model.dragRemove
        withAnimation(.spring(duration: 0.3)) {
            if remove { action() }
            model.drag = nil
            model.dragRemove = false
        }
        if remove { NSSound(named: "Pop")?.play() }
        track(NSEvent.mouseLocation)
    }
}

/// Панель Dock: не становится главным окном и не активирует приложение.
private final class DockPanel: NSPanel {
    nonisolated deinit {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Первый щелчок по неактивной панели сразу срабатывает, без «щелчка для фокуса».
private final class FirstMouseHost<V: View>: NSHostingView<V> {
    nonisolated deinit {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Наблюдатель Универсального доступа, созданный в фоне (передаём на главный поток как есть).
nonisolated struct MiniObserverBox: @unchecked Sendable {
    let observer: AXObserver
}

/// Свёрнутое окно, найденное в фоне (элемент AX передаём на главный поток как есть).
nonisolated struct FoundMini: @unchecked Sendable {
    let id: String
    let pid: pid_t
    let title: String
    let path: String
    let el: AXUIElement
}
