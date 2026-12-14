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
    /// Виджет, которому замеры включены только на время открытой карточки.
    private var tempWatch: String?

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
            if let id = self.tempWatch { DockCatalog.widget(id)?.watch?(false); self.tempWatch = nil }
            DispatchQueue.main.async { self.track(NSEvent.mouseLocation) }
        }
        observeWidgets()
        refreshRunning()
        pollSlow()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Спрятанный Док не опрашивает другие приложения: обновится, когда покажется.
                if self.model.shown { self.pollSlow() } else { SystemDock.ensureRecord() }
            }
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
        model.folder?.stop()
        folderRunning = false
        DockExtras.shared.ownDockActive = false
        DockExtras.shared.hoveredApp = nil
        for id in watching { DockCatalog.widget(id)?.watch?(false) }
        watching = []
        panel?.orderOut(nil)
        panel = nil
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
        guard let panel, let screen else { return }
        let f = screen.frame
        let h = thickness
        let r: NSRect = switch model.position {
        case .bottom: NSRect(x: f.minX, y: f.minY, width: f.width, height: h)
        case .left: NSRect(x: f.minX, y: screen.visibleFrame.minY, width: h, height: screen.visibleFrame.height)
        case .right: NSRect(x: f.maxX - h, y: screen.visibleFrame.minY, width: h, height: screen.visibleFrame.height)
        }
        panel.setFrame(r, display: true)
        syncFolder()
        DispatchQueue.main.async { [weak self] in self?.observeWidgets() }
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

    private func track(_ p: NSPoint) {
        guard let panel, let screen else { return }
        let f = screen.frame
        let dragging = model.drag != nil || model.widgetDrag != nil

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
        panel.ignoresMouseEvents = !inside && !menuOpen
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

    /// Раз в 3 с: метки на значках (из системного Dock через Универсальный доступ) и полна ли корзина.
    /// Опрос идёт в фоне: Универсальный доступ у только что перезапущенного Dock отвечает медленно.
    private var polling = false

    private func pollSlow() {
        SystemDock.ensureRecord()
        guard !polling else { return }
        polling = true
        let mini = model.showMinimized
        Task {
            let (badges, full, minis) = await Task.detached {
                let trash = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) ?? []
                return (Self.systemBadges(), trash.contains { $0 != ".DS_Store" && $0 != ".localized" },
                        mini ? Self.readMinimized() : [])
            }.value
            polling = false
            model.setBadges(badges)
            model.setTrashFull(full)
            applyMinimized(minis)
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

    // MARK: Папка «Загрузки»

    private var folderRunning = false

    /// Следить за «Загрузками», только пока папка в Доке.
    private func syncFolder() {
        if model.folder == nil { model.folder = DownloadsFolder(log: log ?? Logger(subsystem: "dock", category: "dock")) }
        let want = model.showDownloads && panel != nil
        guard want != folderRunning, let f = model.folder else { return }
        folderRunning = want
        want ? f.start() : f.stop()
    }

    func folderTap() {
        guard let f = model.folder else { return }
        if model.cardOpen == "dock.downloads" { card.close(); return }
        if let j = card.justClosed, j.id == "dock.downloads", Date().timeIntervalSince(j.at) < 0.4 { return }
        openCard(DockExtras.Widget(
            id: "dock.downloads", title: String(localized: "Загрузки"), symbol: "arrow.down.circle.fill", tint: .blue, group: .tools,
            cardSize: CGSize(width: 340, height: 400),
            face: { .init(symbol: "arrow.down.circle.fill", tint: .blue, value: "", label: "") },
            card: { AnyView(DownloadsCard(folder: f)) }))
    }

    // MARK: Свёрнутые окна

    /// Свёрнутые окна запущенных приложений — через Универсальный доступ.
    @ObservationIgnored private var miniElements: [String: AXUIElement] = [:]

    private func pollMinimized() {
        guard model.showMinimized else { applyMinimized([]); return }
        Task {
            let minis = await Task.detached { Self.readMinimized() }.value
            applyMinimized(minis)
        }
    }

    private func applyMinimized(_ found: [FoundMini]) {
        miniElements = Dictionary(found.map { ($0.id, $0.el) }, uniquingKeysWith: { a, _ in a })
        let list = found.map { DockModel.Mini(id: $0.id, pid: $0.pid, title: $0.title, appPath: $0.path) }
        if list != model.minimized {
            withAnimation(.spring(duration: 0.3)) { model.minimized = list }
            DispatchQueue.main.async { [weak self] in self?.observeWidgets() }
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

    /// Какие из выбранных виджетов сейчас доступны; следит за реестрами и выбором и пересчитывает.
    private func observeWidgets() {
        let ids = withObservationTracking {
            _ = DockExtras.shared.widgets.count
            _ = IslandExtras.shared.widgets.count
            _ = (model.overflow, model.page, model.apps.count, model.tile, model.pinned)
            return model.widgetIDs.filter { DockCatalog.widget($0) != nil }
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.observeWidgets() }
        }
        guard panel != nil else { return }
        let inline = model.inlineEntries.filter { ids.contains($0) }
        if inline != model.inlineWidgets { model.inlineWidgets = inline }
        layoutWidgets(ids.filter { !inline.contains($0) })
        // Замеры — у всех выбранных: виджеты из стопки и с других страниц тоже бывают на виду.
        let now = Set(ids)
        for id in now.subtracting(watching) { DockCatalog.widget(id)?.watch?(true) }
        for id in watching.subtracting(now) { DockCatalog.widget(id)?.watch?(false) }
        watching = now
        DispatchQueue.main.async { [weak self] in self?.track(NSEvent.mouseLocation) }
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
            case .widget, .placeholder, .control, .separator, .folder, .mini, .trash:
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
        let inRow = model.shownWidgets.contains(w.id) || model.inlineWidgets.contains(w.id) || w.id == "dock.downloads"
        let anchor = inRow ? w.id : "control"
        card.open(w, from: panel, anchor: anchor)
        if !watching.contains(w.id), w.watch != nil {
            w.watch?(true)
            tempWatch = w.id
        }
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

/// Свёрнутое окно, найденное в фоне (элемент AX передаём на главный поток как есть).
nonisolated struct FoundMini: @unchecked Sendable {
    let id: String
    let pid: pid_t
    let title: String
    let path: String
    let el: AXUIElement
}
