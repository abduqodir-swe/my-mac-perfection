import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

/// «Окна»: зелёная кнопка без отдельного стола, клик по Dock сворачивает, выход после последнего окна.
/// Дальше (фаза 4b): раскладки хоткеями и прилипание к краям.
public final class WindowsModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "windows", name: String(localized: "Окна"),
        summary: String(localized: "Прилипание, раскладки, переключатель окон"),
        symbol: "macwindow.on.rectangle", color: .windows, permissions: [.accessibility])

    private var zoom: GreenZoom?
    private var dock: DockClick?
    private var quit: QuitOnLastWindow?
    private var snapping: Snapping?
    private var switcher: WindowSwitcher?
    private var focus: FocusFollowsMouse?
    private var dockPreview: DockPreview?
    private var token: InputHandlerToken?
    /// Наблюдатели мыши (прилипание, перетаскивание у Dock): только смотрят, событие не задерживают.
    private var mouseMonitors: [Any] = []
    private var keyToken: InputHandlerToken?
    private weak var hub: InputHub?
    /// Нажатие забрали — отпускание той же кнопки тоже забираем, чтобы приложение не получило полклика.
    private var swallowUp = false
    private var running = false
    private static var hotkeysRegistered = false
    static let layoutsKey = ModuleDefaults(moduleID: "windows").key("layouts.enabled")

    public init() {}

    public var hotkeys: [HotkeyItem] {
        WindowLayout.allCases.map { HotkeyItem($0.shortcutName, $0.title) }
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        let z = GreenZoom(log: context.log), d = DockClick(log: context.log), q = QuitOnLastWindow(log: context.log)
        zoom = z; dock = d; quit = q
        snapping = Snapping(log: context.log)
        let sw = WindowSwitcher(log: context.log)
        switcher = sw
        let dp = DockPreview(log: context.log)
        dockPreview = dp
        DockExtras.shared.frontClick = { [weak d] pid in d?.performFromOwnDock(pid: pid) ?? false }
        dp.refresh()
        let ff = FocusFollowsMouse(log: context.log)
        ff.paused = { sw.isOpen || dp.isShowing || LayoutMap.shared.isOpen }
        focus = ff
        ff.refresh()
        q.start()
        LayoutEngine.shared.log = context.log
        running = true
        if !Self.hotkeysRegistered {
            Self.hotkeysRegistered = true
            for layout in WindowLayout.allCases {
                KeyboardShortcuts.onKeyDown(for: layout.shortcutName) { [weak self] in
                    guard let self, self.running,
                          UserDefaults.standard.object(forKey: Self.layoutsKey) as? Bool ?? true else { return }
                    LayoutEngine.shared.apply(layout)
                }
            }
        }
        // Раскладки выключены тумблером — их сочетания не держим (иначе они глотают клавиши впустую).
        // onKeyDown выше сам регистрирует сочетания, поэтому при выключенном тумблере их явно отпускаем.
        if UserDefaults.standard.object(forKey: Self.layoutsKey) as? Bool ?? true {
            Hotkeys.enable(hotkeys.map(\.name))
        } else {
            Hotkeys.disable(hotkeys.map(\.name))
        }
        hub = context.input
        // Переключатель окон — раньше всех (⌘Q и ⌘W внутри него не должны уйти защите выхода).
        keyToken = context.input.register(owner: descriptor.id, priority: 300, events: [.keyDown, .keyUp, .flagsChanged]) { type, event in
            sw.handle(type, event)
        }
        refreshMouse()
        switch context.input.state {
        case .running: return .running
        case .suspended: return .limited(String(localized: "Перехват отключён аварийной комбинацией"))
        case .noPermission: return .limited(String(localized: "Нужен «Универсальный доступ»"))
        default: return .limited(String(localized: "Перехватчик не создан"))
        }
    }

    public func deactivate() {
        running = false
        Hotkeys.disable(hotkeys.map(\.name))
        if let token { hub?.unregister(token) }
        if let keyToken { hub?.unregister(keyToken) }
        token = nil
        keyToken = nil
        swallowUp = false
        removeMouseMonitors()
        switcher?.cancel()
        switcher = nil
        focus?.stop()
        focus = nil
        dockPreview?.stop()
        dockPreview = nil
        DockExtras.shared.frontClick = nil
        quit?.stop()
        zoom?.reset()
        zoom = nil; dock = nil; quit = nil; snapping = nil
    }

    public func settingsView() -> AnyView { AnyView(WindowsSettings(module: self)) }

    func previewSwitcher(_ style: SwitcherStyle) { switcher?.preview(style) }
    func refreshFocus() { focus?.refresh() }
    func refreshDockPreview() { dockPreview?.refresh() }

    /// Мышь слушаем только под включённые функции. В перехватчик (он держит каждый клик, пока мы решаем) —
    /// только нажатие и отпускание, и только для зелёной кнопки и клика по Dock. Перетаскивания и
    /// отпускания для прилипания — наблюдателем, без задержки ввода.
    func refreshMouse() {
        guard running, let hub else { return }
        let tapNeeded = (zoom?.isEnabled ?? false) || (dock?.isEnabled ?? false)
        if tapNeeded, token == nil {
            token = hub.register(owner: descriptor.id, priority: 90, events: [.leftMouseDown, .leftMouseUp]) { [unowned self] type, event in
                self.handle(type, event)
            }
        } else if !tapNeeded, let t = token {
            hub.unregister(t)
            token = nil
            swallowUp = false
        }
        let watchNeeded = (snapping?.isEnabled ?? false) || (dock?.isEnabled ?? false)
        if watchNeeded, mouseMonitors.isEmpty {
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.observe(e) }) {
                mouseMonitors.append(g)
            }
            // Свои окна (настройки) глобальный наблюдатель не видит.
            if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.observe(e); return e }) {
                mouseMonitors.append(l)
            }
        } else if !watchNeeded {
            removeMouseMonitors()
        }
    }

    private func removeMouseMonitors() {
        mouseMonitors.forEach { NSEvent.removeMonitor($0) }
        mouseMonitors = []
    }

    func restartQuit() {
        quit?.stop()
        quit?.start()
    }

    /// Самопроверка: zoom | at <x> <y> | dock <minimize|hide|cycle> | restore | close — над передним приложением.
    public func debug(_ arg: String, log: Logger) {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let pid = front.processIdentifier
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "zoom":
            if let w = AX.windows(of: pid, visibleOnly: true).first { zoom?.debugToggle(w) }
        case "at":
            guard p.count == 3, let x = Double(p[1]), let y = Double(p[2]), let e = AX.element(at: CGPoint(x: x, y: y)) else { return }
            log.notice("at: role=\(AX.string(e, kAXRoleAttribute) ?? "-", privacy: .public) sub=\(AX.string(e, kAXSubroleAttribute) ?? "-", privacy: .public) title=\(AX.string(e, kAXTitleAttribute) ?? "-", privacy: .public)")
        case "frame":
            if let w = AX.windows(of: pid).first, let f = AX.frame(w) {
                log.notice("frame: \(front.bundleIdentifier ?? "?", privacy: .public) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))")
            }
        case "dock":
            dock?.debugPerform(DockClick.Action(rawValue: p.count > 1 ? p[1] : "minimize") ?? .minimize, pid: pid)
        case "dockinfo":
            guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
            let list = AX.elements(AXUIElementCreateApplication(dockApp.processIdentifier), kAXChildrenAttribute).first
            for item in list.map({ AX.elements($0, kAXChildrenAttribute) })?.prefix(40) ?? [] {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &v)
                let bid = (v as? URL).flatMap { Bundle(url: $0)?.bundleIdentifier } ?? "-"
                if bid == front.bundleIdentifier {
                    log.notice("dock: role=\(AX.string(item, kAXRoleAttribute) ?? "-", privacy: .public) sub=\(AX.string(item, kAXSubroleAttribute) ?? "-", privacy: .public) bid=\(bid, privacy: .public)")
                }
            }
        case "list":
            let app = AXUIElementCreateApplication(pid)
            var v: CFTypeRef?
            let r = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
            let ws = (v as? [AXUIElement]) ?? []
            log.notice("list: \(front.bundleIdentifier ?? "?", privacy: .public) err=\(r.rawValue) окон=\(ws.count) \(ws.map { "\(AX.string($0, kAXSubroleAttribute) ?? "-") min=\(AX.bool($0, kAXMinimizedAttribute))" }.joined(separator: "; "), privacy: .public)")
        case "offscreen":
            // offscreen — сдвинуть окно наполовину за левый край (сценарий автора)
            if let w = AX.windows(of: pid, visibleOnly: true).first, let f = AX.frame(w) {
                AX.setFrame(w, CGRect(x: -f.width / 2, y: f.minY, width: f.width, height: f.height))
            }
        case "magnet":
            // magnet <layout> — магнитом в раскладку и замеры рамки по ходу
            guard p.count > 1, let l = WindowLayout(rawValue: p[1]), let w = AX.windows(of: pid, visibleOnly: true).first,
                  let f = AX.frame(w), let v = AX.visibleFrame(containing: CGRect(x: max(f.minX, 0), y: f.minY, width: 10, height: 10)) else { return }
            let target = l.rect(in: v, current: f)
            let path = Snapping.magnetPath(for: l, from: f.origin, to: target, visible: v)
            let style = p.count > 2 ? SnapStyle(rawValue: p[2]) ?? .current : .current
            MagnetMove.run(w, size: target.size, from: path.start, to: target.origin, back: path.back, style: style)
            let box = UncheckedAX(w)
            for ms in [40, 120, 200, 280, 360, 440, 520, 600, 680, 800] {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                    if let r = AX.frame(box.element) { log.notice("magnet \(ms) мс: x=\(Int(r.minX)) y=\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))") }
                }
            }
        case "snapself":
            // snapself [style] [edge] — окно (edge — отпущено уже у края, как при настоящем перетаскивании) настроек прилипает выбранным стилем и возвращается; кадры в лог
            let style = p.count > 1 ? SnapStyle(rawValue: p[1]) ?? .current : .current
            if !SnapPreview.run(style, fromEdge: p.count > 2 && p[2] == "edge", log: { log.notice("\($0, privacy: .public)") }) { log.notice("snapself: окна настроек нет") }
        case "magnetself":
            // Магнитом — окно самого приложения (проверка, что своё окно не роняет приложение).
            guard let w = AX.windows(of: ProcessInfo.processInfo.processIdentifier).first, let f = AX.frame(w),
                  let v = AX.visibleFrame(containing: f) else { log.notice("magnetself: окна нет"); return }
            WindowAnimator.animate(w, from: f, to: WindowLayout.leftHalf.rect(in: v, current: f), duration: 0.56, style: .magnetic)
            let box = UncheckedAX(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let r = AX.frame(box.element) { log.notice("magnetself: x=\(Int(r.minX)) w=\(Int(r.width))") }
                WindowAnimator.animate(box.element, from: AX.frame(box.element) ?? f, to: f, duration: 0.3)
            }
        case "dockpreview":
            // dockpreview — превью окон переднего приложения (без снимков); dockpreview off
            // dockpreview <bundle id> — превью этого приложения
            if p.count > 1, p[1] == "off" { dockPreview?.hide() } else {
                let target = p.count > 1 ? NSRunningApplication.runningApplications(withBundleIdentifier: p[1]).first?.processIdentifier ?? pid : pid
                dockPreview?.debugShow(pid: target)
                let items = self.dockPreview?.model.items ?? []
                log.notice("dockpreview: окно \(self.dockPreview?.debugWindowNumber ?? 0) окон \(items.count) на других столах \(items.filter(\.otherSpace).count)")
            }
        case "focusat":
            // focusat <x> <y> — какое окно под точкой видит фокус за курсором
            if p.count == 3, let x = Double(p[1]), let y = Double(p[2]) {
                let hit = FocusFollowsMouse.window(at: CGPoint(x: x, y: y), own: ProcessInfo.processInfo.processIdentifier)
                let name = hit.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier } ?? "-"
                log.notice("focusat: \(name, privacy: .public) окно \(hit?.id ?? 0) skylight=\(SkyLight.available)")
            }
        case "switch":
            // switch <row|island|grid|carousel> — открыть и держать; switch next|prev|off; switch demo <вид>
            switch p.count > 1 ? p[1] : "" {
            case "next": switcher?.step(1)
            case "prev": switcher?.step(-1)
            case "off": switcher?.cancel()
            case "demo": switcher?.preview(SwitcherStyle(rawValue: p.count > 2 ? p[2] : "") ?? WindowSwitcher.style)
            case let s:
                switcher?.preview(SwitcherStyle(rawValue: s) ?? WindowSwitcher.style, hold: true)
                log.notice("switch: окно \(self.switcher?.debugWindowNumber ?? 0) окон \(self.switcher?.model.items.count ?? 0) других столов \(self.switcher?.model.items.filter(\.otherSpace).count ?? 0) приложения \(Set(self.switcher?.model.items.map(\.appName) ?? []).sorted().joined(separator: ","), privacy: .public) превью \(ThumbnailStore.permitted)")
            }
        case "map":
            // map <strip|mini|columns|fan> — показать карту у выреза; map off — закрыть
            if p.count > 1, let s = LayoutMapStyle(rawValue: p[1]) {
                let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
                if let screen { LayoutMap.shared.open(on: screen, style: s) }
                log.notice("map: окно \(LayoutMap.shared.debugWindowNumber) плиток \(LayoutMap.shared.model.tiles.count)")
            } else {
                LayoutMap.shared.close()
            }
        case "mapext":
            // mapext <вид> — карта на экране без челки
            if p.count > 1, let s = LayoutMapStyle(rawValue: p[1]),
               let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top == 0 }) {
                LayoutMap.shared.open(on: screen, style: s)
            }
        case "maphover":
            // maphover <номер плитки>
            if p.count > 1, let i = Int(p[1]) { LayoutMap.shared.debugHover(i) }
        case "mappreview":
            LayoutMap.shared.preview(LayoutMapStyle(rawValue: p.count > 1 ? p[1] : "") ?? LayoutMap.style)
        case "zone":
            // zone <layout> | zone off — показать зону прилипания на экране под курсором
            snapping?.debugZone(p.count > 1 ? p[1] : "off")
        case "hktest":
            KeyboardShortcuts.setShortcut(.init(.leftArrow, modifiers: [.control, .option]), for: WindowLayout.centerThird.shortcutName)
            KeyboardShortcuts.setShortcut(.init(.rightArrow, modifiers: [.control]), for: WindowLayout.nextDisplay.shortcutName)
            KeyboardShortcuts.setShortcut(.init(.n, modifiers: [.command]), for: WindowLayout.restore.shortcutName)
        case "hkcheck":
            Task {
                for l in [WindowLayout.centerThird, .nextDisplay, .restore] {
                    let c = await HotkeyConflicts.check(l.shortcutName)
                    log.notice("hk \(l.rawValue, privacy: .public): \(c?.text ?? "свободно", privacy: .public)")
                }
            }
        case "hkreset":
            KeyboardShortcuts.reset(WindowLayout.allCases.map(\.shortcutName))
        case "layout":
            if p.count > 1, let l = WindowLayout(rawValue: p[1]) { LayoutEngine.shared.apply(l) }
        case "restore":
            AX.windows(of: pid).forEach { AX.set($0, kAXMinimizedAttribute, false) }
        case "close":
            if let w = AX.windows(of: pid).first, let b = AX.element(w, kAXCloseButtonAttribute) {
                AXUIElementPerformAction(b, kAXPressAction as CFString)
            }
        default: break
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if type == .leftMouseUp {
            if swallowUp { swallowUp = false; return .swallow }
            return .pass
        }
        guard type == .leftMouseDown else { return .pass }
        let p = event.location
        // Зелёная кнопка: AX-хит-тест (зависшее приложение держит ввод до 0,15 с) — только когда клик
        // в углу окна с кнопками. Окно под курсором берём у оконного сервера: он отвечает всегда.
        if let zoom, zoom.wants(event), Self.inButtonCorner(p),
           zoom.mouseDown(event, hit: AX.element(at: p)) {
            swallowUp = true
            return .swallow
        }
        // Клик по Dock не забираем: действие — на отпускании (см. DockClick). Спрашиваем только процесс Dock.
        if let dock, dock.wants(event) {
            dock.mouseDown(event, hit: DockStrip.element(at: p))
        }
        return .pass
    }

    /// Точка в полосе кнопок окна (сверху, у левого или правого края — справа при письме справа налево)
    /// у верхних окон под курсором, до первого обычного окна включительно. Поля с запасом: у окон
    /// с высокой панелью инструментов кнопки ниже.
    private static func inButtonCorner(_ p: CGPoint) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        for w in WindowList.onScreen(maxAge: 0) where w.rect.contains(p) {
            if w.pid == own, !WindowList.catchesMouse(w.id) { continue }
            if (0...8).contains(w.layer) {
                let r = w.rect
                if p.y - r.minY <= 90, p.x - r.minX <= 130 || r.maxX - p.x <= 130 { return true }
            }
            if w.layer == 0 { return false }
        }
        return false
    }

    /// Наблюдатель мыши: событие уже ушло приложению. Решения не нужны — прилипание и Dock только смотрят.
    private func observe(_ e: NSEvent) {
        // Аварийная комбинация (или нет перехватчика) — молчим, как раньше в перехватчике.
        guard hub?.state == .running, let cg = e.cgEvent else { return }
        let p = cg.location, flags = cg.flags
        switch e.type {
        case .leftMouseDown:
            // Нажатие для Dock уже разобрал перехватчик (там же решается, забрать ли клик зелёной кнопке).
            snapping?.mouseDown(at: p, flags: flags)
        case .leftMouseDragged:
            dock?.mouseDragged(cg)
            snapping?.mouseDragged(at: p, flags: flags)
        case .leftMouseUp:
            dock?.mouseUp(cg)
            snapping?.mouseUp(at: p)
        default:
            break
        }
    }
}

// MARK: - Настройки

struct WindowsSettings: View {
    let module: WindowsModule
    @AppStorage(GreenZoom.enabledKey) private var zoomOn = true
    @AppStorage(DockClick.enabledKey) private var dockOn = false
    @AppStorage(DockClick.actionKey) private var dockAction = DockClick.Action.minimize.rawValue
    @AppStorage(QuitOnLastWindow.enabledKey) private var quitOn = false
    @State private var exceptions = QuitOnLastWindow.exceptions
    @AppStorage(WindowsModule.layoutsKey) private var layoutsOn = true
    @AppStorage(Snapping.enabledKey) private var snapOn = true
    @AppStorage(SnapStyle.key) private var snapStyle = SnapStyle.magnet.rawValue
    @AppStorage(LayoutMap.enabledKey) private var mapOn = true
    @AppStorage(LayoutMap.styleKey) private var mapStyle = LayoutMapStyle.columns.rawValue
    @AppStorage(WindowSwitcher.enabledKey) private var switcherOn = true
    @AppStorage(WindowSwitcher.styleKey) private var switcherStyle = SwitcherStyle.row.rawValue
    @AppStorage(WindowSwitcher.commandTabKey) private var commandTab = false
    @AppStorage(FocusFollowsMouse.enabledKey) private var focusOn = false
    @AppStorage(FocusFollowsMouse.modeKey) private var focusMode = FocusFollowsMouse.Mode.raise.rawValue
    @AppStorage(FocusFollowsMouse.delayKey) private var focusDelay = 0.18
    @AppStorage(DockPreview.enabledKey) private var dockPreviewOn = true
    /// Какие настройки встроенного прилипания macOS включены (мешают нашему: две рамки, двойная анимация).
    @State private var systemTiling = Snapping.systemTilingOn
    @State private var permitted = ThumbnailStore.permitted

    var body: some View {
        Group {
            snapSection
            if snapOn && mapOn { ZonesSection() }
            focusSection
            dockSection
            switcherSection
            layoutsSection
            SettingsSection(String(localized: "Зелёная кнопка")) {
                Row(String(localized: "Разворачивать без отдельного стола")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.s) {
                        InfoButton(String(localized: "Повторное нажатие возвращает прежний размер. С ⌥ кнопка работает как в macOS."))
                        toggle($zoomOn, String(localized: "Зелёная кнопка"))
                    }
                }
                .onChange(of: zoomOn) { _, _ in module.refreshMouse() }
            }
            SettingsSection(String(localized: "Выход после последнего окна")) {
                Row(String(localized: "Включено")) { EmptyView() } trailing: {
                    toggle($quitOn, String(localized: "Выход после последнего окна"))
                }
                .onChange(of: quitOn) { _, _ in module.restartQuit() }
                if quitOn {
                    Row(String(localized: "Исключения")) { EmptyView() } trailing: { AddExceptionMenu(exceptions: $exceptions) }
                    if !exceptions.isEmpty {
                        FreeRow {
                            FlowChips(items: exceptions) { id in
                                exceptions.removeAll { $0 == id }
                                QuitOnLastWindow.exceptions = exceptions
                            }
                        }
                    }
                }
            }
        }
    }

    private var tilingList: String { systemTiling.joined(separator: ", ") }

    private func toggle(_ isOn: Binding<Bool>, _ label: String) -> some View {
        Toggle("", isOn: isOn).toggleStyle(TintedToggleStyle()).labelsHidden().accessibilityLabel(label)
    }

    @ViewBuilder private var snapSection: some View {
        let current = SnapStyle(rawValue: snapStyle) ?? .magnet
        SettingsSection(String(localized: "Прилипание к краям")) {
            Row(String(localized: "Включено")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Тащи окно к краю и отпусти: углы дают четверти, верх весь экран. С ⌥ окно не прилипает."))
                    toggle($snapOn, String(localized: "Прилипание к краям"))
                }
            }
            .onChange(of: snapOn) { _, _ in module.refreshMouse() }
            .task {
                // Пока страница открыта — следим: пользователь выключит настройку macOS или выдаст разрешение и вернётся.
                while !Task.isCancelled {
                    systemTiling = Snapping.systemTilingOn
                    permitted = ThumbnailStore.permitted
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            if snapOn {
                if !systemTiling.isEmpty {
                    Row(String(localized: "Мешает прилипание macOS")) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    } trailing: {
                        HStack(spacing: Spacing.s) {
                            InfoButton(String(localized: "Выключи в Системных настройках: Рабочий стол и Dock → Окна → \(tilingList)."))
                            Button("Открыть") { Snapping.openSystemSettings() }.buttonStyle(.secondary).fixedSize()
                        }
                    }
                }
                Row(String(localized: "Анимация")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.s) {
                        Picker("", selection: $snapStyle) {
                            ForEach(SnapStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                        Button("Показать") { SnapPreview.run(current) }
                            .buttonStyle(.secondary)
                            .fixedSize()
                            .disabled(current == .none)
                    }
                }
                Row(String(localized: "Карта раскладок у выреза"), subtitle: String(localized: "Когда тащишь окно к вырезу")) { EmptyView() } trailing: {
                    toggle($mapOn, String(localized: "Карта раскладок у выреза"))
                }
                if mapOn {
                    Row(String(localized: "Вид карты")) { EmptyView() } trailing: {
                        HStack(spacing: Spacing.s) {
                            Picker("", selection: $mapStyle) {
                                ForEach(LayoutMapStyle.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            .pickerStyle(.menu).labelsHidden().fixedSize()
                            Button("Показать") { LayoutMap.shared.preview(LayoutMapStyle(rawValue: mapStyle) ?? .columns) }
                                .buttonStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
        }
    }

    private var focusSection: some View {
        SettingsSection(String(localized: "Фокус за курсором")) {
            Row(String(localized: "Включено")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Окно под курсором становится активным без щелчка, когда курсор на нём задержался."))
                    toggle($focusOn, String(localized: "Фокус за курсором"))
                }
            }
            .onChange(of: focusOn) { _, _ in module.refreshFocus() }
            if focusOn {
                Row(String(localized: "Окно под курсором"),
                    subtitle: focusMode == FocusFollowsMouse.Mode.noRaise.rawValue && !SkyLight.available
                        ? String(localized: "На этой macOS окно всё равно поднимется") : nil) { EmptyView() } trailing: {
                    Picker("", selection: $focusMode) {
                        ForEach(FocusFollowsMouse.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row(String(localized: "Задержка"), subtitle: String(localized: "\(Int((focusDelay * 1000).rounded())) мс")) { EmptyView() } trailing: {
                    Slider(value: $focusDelay, in: 0...0.6, step: 0.02).frame(width: 160)
                        .accessibilityLabel("Задержка фокуса")
                }
            }
        }
    }

    private var dockSection: some View {
        SettingsSection("Dock") {
            Row(String(localized: "Превью окон"), subtitle: String(localized: "При наведении на значок")) { EmptyView() } trailing: {
                toggle($dockPreviewOn, String(localized: "Превью в Dock"))
            }
            .onChange(of: dockPreviewOn) { _, _ in module.refreshDockPreview() }
            Row(String(localized: "Клик по значку"), subtitle: String(localized: "Убирает окна активного приложения")) { EmptyView() } trailing: {
                toggle($dockOn, String(localized: "Клик по Dock"))
            }
            .onChange(of: dockOn) { _, _ in module.refreshMouse() }
            if dockOn {
                Row(String(localized: "Действие")) { EmptyView() } trailing: {
                    Picker("", selection: $dockAction) {
                        ForEach(DockClick.Action.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
        }
    }

    private var switcherSection: some View {
        SettingsSection(String(localized: "Переключатель окон")) {
            Row(String(localized: "Включено")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(commandTab
                        ? String(localized: "Держи ⌘ и нажимай Tab, отпусти на нужном окне. Подсказки клавиш внизу панели.")
                        : String(localized: "Держи ⌥ и нажимай Tab, отпусти на нужном окне. Подсказки клавиш внизу панели."))
                    toggle($switcherOn, String(localized: "Переключатель окон"))
                }
            }
            if switcherOn {
                Row(String(localized: "Вид")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.s) {
                        Picker("", selection: $switcherStyle) {
                            ForEach(SwitcherStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                        Button("Показать") { module.previewSwitcher(SwitcherStyle(rawValue: switcherStyle) ?? .row) }
                            .buttonStyle(.secondary)
                            .fixedSize()
                    }
                }
                Row(String(localized: "Вместо ⌘Tab"), subtitle: commandTab ? nil : String(localized: "Открывается по ⌥Tab")) { EmptyView() } trailing: {
                    toggle($commandTab, String(localized: "Вместо ⌘Tab"))
                }
                if !permitted {
                    Row(String(localized: "Без превью окон"), subtitle: String(localized: "Нужна «Запись экрана»")) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    } trailing: {
                        Button("Разрешить") {
                            CGRequestScreenCaptureAccess()
                            permitted = ThumbnailStore.permitted
                        }
                        .buttonStyle(.secondary)
                        .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder private var layoutsSection: some View {
        SettingsSection(String(localized: "Раскладки хоткеями")) {
            Row(String(localized: "Включено")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Повторное нажатие половины меняет ширину: ½, ⅔, ⅓."))
                    toggle($layoutsOn, String(localized: "Раскладки хоткеями"))
                }
            }
            .onChange(of: layoutsOn) { _, on in
                let names = WindowLayout.allCases.map(\.shortcutName)
                on ? Hotkeys.enable(names) : Hotkeys.disable(names)
            }
        }
        if layoutsOn {
            ForEach(WindowLayout.groups, id: \.0) { group in
                SettingsSection(group.0) {
                    ForEach(group.1) { layout in
                        Row(layout.title) { EmptyView() } trailing: { HotkeyField(layout.shortcutName) }
                    }
                }
            }
        }
    }
}

/// Строка со своим содержимым (чипы, редактор, кнопка): в своих темах — с отступами карточки,
/// в «Системном» отступы даёт форма.
struct FreeRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.themeStyle) private var style

    var body: some View {
        if style == .native {
            content
        } else {
            content
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// «Добавить» — меню запущенных приложений для исключений.
struct AddExceptionMenu: View {
    @Binding var exceptions: [String]

    var body: some View {
        Menu("Добавить") {
            ForEach(candidates, id: \.bundleIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                    guard let id = app.bundleIdentifier else { return }
                    exceptions.append(id)
                    QuitOnLastWindow.exceptions = exceptions
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var candidates: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !exceptions.contains($0.bundleIdentifier!) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
}

/// Чипы приложений по строкам.
struct FlowChips: View {
    let items: [String]
    let remove: (String) -> Void

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 4).map { Array(items[$0..<min($0 + 4, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { id in chip(id) }
                }
            }
        }
    }

    private func chip(_ id: String) -> some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
        return HStack(spacing: 5) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
            }
            Text(name).font(Typo.caption).foregroundStyle(Palette.textPrimary).lineLimit(1)
            Button { remove(id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Убрать из исключений")
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Capsule().fill(Palette.fill))
    }
}

/// Свои зоны для карты раскладок: список и редактор сетки.
struct ZonesSection: View {
    @State private var zones = CustomZones.all
    @State private var editing = false

    var body: some View {
        SettingsSection(String(localized: "Мои зоны"), footer: String(localized: "Появляются на карте раскладок")) {
            ForEach(zones) { z in
                Row(z.title) {
                    ZoneGlyph(unit: z.unit, active: true).frame(width: 30, height: 20)
                } trailing: {
                    Button {
                        zones.removeAll { $0.id == z.id }
                        CustomZones.all = zones
                    } label: {
                        Image(systemName: "trash").foregroundStyle(Palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Удалить зону")
                }
            }
            if editing {
                FreeRow {
                    GridEditor(onSave: { z in
                        zones.append(z)
                        CustomZones.all = zones
                        editing = false
                    }, onCancel: { editing = false })
                }
            } else {
                FreeRow {
                    Button("Новая зона") { editing = true }.buttonStyle(.secondary)
                }
            }
        }
    }
}
