import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

/// «Окна»: зелёная кнопка без отдельного стола, клик по Dock сворачивает, выход после последнего окна.
/// Дальше (фаза 4b): раскладки хоткеями и прилипание к краям.
public final class WindowsModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "windows", name: String(localized: "Окна"),
        summary: String(localized: "Зелёная кнопка, клик по Dock, выход после последнего окна"),
        symbol: "macwindow.on.rectangle", color: .windows, permissions: [.accessibility])

    private var zoom: GreenZoom?
    private var dock: DockClick?
    private var quit: QuitOnLastWindow?
    private var snapping: Snapping?
    private var switcher: WindowSwitcher?
    private var focus: FocusFollowsMouse?
    private var dockPreview: DockPreview?
    private var token: InputHandlerToken?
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
        if UserDefaults.standard.object(forKey: Self.layoutsKey) as? Bool ?? true { Hotkeys.enable(hotkeys.map(\.name)) }
        hub = context.input
        // Переключатель окон — раньше всех (⌘Q и ⌘W внутри него не должны уйти защите выхода).
        keyToken = context.input.register(owner: descriptor.id, priority: 300, events: [.keyDown, .keyUp, .flagsChanged]) { type, event in
            sw.handle(type, event)
        }
        token = context.input.register(owner: descriptor.id, priority: 90, events: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { [unowned self] type, event in
            self.handle(type, event)
        }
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
        switcher?.cancel()
        switcher = nil
        focus?.stop()
        focus = nil
        dockPreview?.stop()
        dockPreview = nil
        quit?.stop()
        zoom?.reset()
        zoom = nil; dock = nil; quit = nil; snapping = nil
    }

    public func settingsView() -> AnyView { AnyView(WindowsSettings(module: self)) }

    func previewSwitcher(_ style: SwitcherStyle) { switcher?.preview(style) }
    func refreshFocus() { focus?.refresh() }
    func refreshDockPreview() { dockPreview?.refresh() }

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
        let p = event.location, flags = event.flags
        // Прилипание ничего не решает в перехватчике — только наблюдает, работа идёт следом на главной очереди.
        switch type {
        case .leftMouseDragged:
            DispatchQueue.main.async { [weak self] in self?.snapping?.mouseDragged(at: p, flags: flags) }
            return .pass
        case .leftMouseUp:
            if swallowUp { swallowUp = false; return .swallow }
            DispatchQueue.main.async { [weak self] in self?.snapping?.mouseUp(at: p) }
            return .pass
        default:
            break
        }
        if zoom?.mouseDown(event) == true || dock?.mouseDown(event) == true {
            swallowUp = true
            return .swallow
        }
        DispatchQueue.main.async { [weak self] in self?.snapping?.mouseDown(at: p, flags: flags) }
        return .pass
    }
}

// MARK: - Настройки

struct WindowSection<Content: View>: View {
    let title: String
    let summary: String
    let symbol: String
    @Binding var isOn: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let tint = ModuleColor.windows.color
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                IconTile(symbol, color: tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
                    Text(summary).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $isOn).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                    .accessibilityLabel(title)
            }
            if isOn { content }
        }
    }
}

struct WindowsSettings: View {
    let module: WindowsModule
    @AppStorage(GreenZoom.enabledKey) private var zoomOn = true
    @AppStorage(DockClick.enabledKey) private var dockOn = true
    @AppStorage(DockClick.actionKey) private var dockAction = DockClick.Action.minimize.rawValue
    @AppStorage(QuitOnLastWindow.enabledKey) private var quitOn = true
    @State private var exceptions = QuitOnLastWindow.exceptions
    @AppStorage(WindowsModule.layoutsKey) private var layoutsOn = true
    @AppStorage(Snapping.enabledKey) private var snapOn = true
    @AppStorage(WindowSwitcher.enabledKey) private var switcherOn = true
    @AppStorage(FocusFollowsMouse.enabledKey) private var focusOn = false
    @AppStorage(DockPreview.enabledKey) private var dockPreviewOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            WindowSection(title: String(localized: "Прилипание к краям"), summary: String(localized: "Тащишь окно к краю — проступает зона, отпустил — окно примагничивается. Углы — четверти, верх — весь экран, вырез — карта раскладок. С ⌥ — не прилипает"),
                          symbol: "rectangle.inset.filled.and.cursorarrow", isOn: $snapOn) {
                SystemTilingNote()
                SnapStyleSettings()
                LayoutMapSettings()
            }
            WindowSection(title: String(localized: "Фокус за курсором"), summary: String(localized: "Окно под курсором становится активным без щелчка, когда курсор на нём задержался"),
                          symbol: "cursorarrow.motionlines", isOn: $focusOn) {
                FocusSettings()
            }
            .onChange(of: focusOn) { _, _ in module.refreshFocus() }
            WindowSection(title: String(localized: "Превью в Dock"), summary: String(localized: "Навёл на иконку — над ней окна приложения. Щелчок — окно впереди, крестик — закрыть"),
                          symbol: "dock.arrow.up.rectangle", isOn: $dockPreviewOn) { EmptyView() }
            .onChange(of: dockPreviewOn) { _, _ in module.refreshDockPreview() }
            WindowSection(title: String(localized: "Переключатель окон"), summary: String(localized: "Держишь ⌘, Tab — следующее окно, ⇧Tab — назад, отпустил — окно впереди. Стрелки, W — закрыть окно, Q — выйти, esc — отмена"),
                          symbol: "rectangle.stack", isOn: $switcherOn) {
                SwitcherSettings(module: module)
            }
            WindowSection(title: String(localized: "Раскладки хоткеями"), summary: String(localized: "Половины, четверти, трети, центр, соседний монитор. Повторное нажатие половины: ½ → ⅔ → ⅓"),
                          symbol: "rectangle.split.2x2", isOn: $layoutsOn) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    ForEach(WindowLayout.groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            SectionLabel(group.0)
                            Card {
                                ForEach(group.1) { layout in
                                    Row(layout.title) {
                                        IconTile(layout.symbol, color: ModuleColor.windows.color, size: 24)
                                    } trailing: {
                                        HotkeyField(layout.shortcutName)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: layoutsOn) { _, on in
                let names = WindowLayout.allCases.map(\.shortcutName)
                on ? Hotkeys.enable(names) : Hotkeys.disable(names)
            }
            WindowSection(title: String(localized: "Зелёная кнопка"), summary: String(localized: "Разворачивает окно на весь экран без отдельного стола. Ещё раз — прежний размер. С ⌥ — как в macOS"),
                          symbol: "arrow.up.left.and.arrow.down.right", isOn: $zoomOn) { EmptyView() }
            WindowSection(title: String(localized: "Клик по Dock"), summary: String(localized: "Клик по иконке активного приложения убирает его окна"),
                          symbol: "dock.rectangle", isOn: $dockOn) {
                Picker("", selection: $dockAction) {
                    ForEach(DockClick.Action.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 360)
            }
            WindowSection(title: String(localized: "Выход после последнего окна"), summary: String(localized: "Закрыл последнее окно — приложение завершается. Кроме исключений"),
                          symbol: "xmark.rectangle", isOn: $quitOn) {
                ExceptionsList(exceptions: $exceptions)
            }
            .onChange(of: quitOn) { _, _ in module.restartQuit() }
        }
    }
}

/// Исключения: чипы приложений с крестиком; «Добавить» — меню запущенных приложений.
struct ExceptionsList: View {
    @Binding var exceptions: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            FlowChips(items: exceptions) { id in
                exceptions.removeAll { $0 == id }
                QuitOnLastWindow.exceptions = exceptions
            }
            Menu("Добавить приложение") {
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
            .font(Typo.caption)
        }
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
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Capsule().fill(Palette.fill))
    }
}

/// Подсказка: встроенное прилипание macOS мешает нашему (две рамки, двойная анимация).
/// Меняет настройку сам пользователь — кнопка открывает нужный раздел.
struct SystemTilingNote: View {
    @State private var on = Snapping.systemTilingOn

    var body: some View {
        Group {
            if !on.isEmpty {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("macOS тоже раскладывает окна — из-за этого её белая рамка и двойная анимация. Выключи в Системных настройках: Рабочий стол и Dock → Окна → \(on.joined(separator: ", ")).")
                            .font(Typo.caption).foregroundStyle(Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Открыть Системные настройки") { Snapping.openSystemSettings() }
                            .buttonStyle(.secondary)
                    }
                }
                .padding(Spacing.m)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.warning.opacity(0.12)))
            }
        }
        .task {
            // Пока страница открыта — следим: пользователь выключит настройку и вернётся.
            while !Task.isCancelled {
                on = Snapping.systemTilingOn
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Анимация прилипания: выпадающее меню и показ на окне настроек.
struct SnapStyleSettings: View {
    @AppStorage(SnapStyle.key) private var style = SnapStyle.magnet.rawValue

    var body: some View {
        let tint = ModuleColor.windows.color
        let current = SnapStyle(rawValue: style) ?? .magnet
        Card {
            Row(String(localized: "Анимация прилипания"), subtitle: Self.about(current)) {
                IconTile(current.symbol, color: tint, size: 24)
            } trailing: {
                HStack(spacing: Spacing.s) {
                    Picker("", selection: $style) {
                        ForEach(SnapStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    Button("Показать") { SnapPreview.run(current) }
                        .buttonStyle(.secondary)
                        .fixedSize()
                        .disabled(current == .none)
                }
            }
        }
    }

    private static func about(_ s: SnapStyle) -> String {
        switch s {
        case .magnet: String(localized: "Отходит назад, резко разгоняется и щёлкает о край")
        case .spring: String(localized: "Влетает, проскакивает край и пружинит назад")
        case .sling: String(localized: "Оттягивается с дрожью, выстреливает и отскакивает от края")
        case .comet: String(localized: "Стремительный рывок, за окном тают следы")
        case .impact: String(localized: "Врезается в край — по экрану бежит волна")
        case .none: String(localized: "Окно сразу встаёт на место")
        }
    }
}

/// Карта раскладок у выреза: вкл/выкл, вид (выпадающее меню), показ и свои сетки.
struct LayoutMapSettings: View {
    @AppStorage(LayoutMap.enabledKey) private var mapOn = true
    @AppStorage(LayoutMap.styleKey) private var style = LayoutMapStyle.columns.rawValue
    @State private var zones = CustomZones.all
    @State private var editing = false

    var body: some View {
        let tint = ModuleColor.windows.color
        VStack(alignment: .leading, spacing: Spacing.s) {
            Card {
                Row(String(localized: "Карта раскладок у выреза")) {
                    IconTile("rectangle.3.group", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: $mapOn).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                        .accessibilityLabel("Карта раскладок у выреза")
                }
                if mapOn {
                    Row(String(localized: "Вид карты")) {
                        IconTile("square.grid.2x2", color: tint, size: 24)
                    } trailing: {
                        HStack(spacing: Spacing.s) {
                            Picker("", selection: $style) {
                                ForEach(LayoutMapStyle.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            .pickerStyle(.menu).labelsHidden().fixedSize()
                            Button("Показать") { LayoutMap.shared.preview(LayoutMapStyle(rawValue: style) ?? .columns) }
                                .buttonStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            if mapOn {
                SectionLabel(String(localized: "Мои зоны"))
                Card {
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
                        GridEditor(onSave: { z in
                            zones.append(z)
                            CustomZones.all = zones
                            editing = false
                        }, onCancel: { editing = false })
                        .padding(Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Button("Новая зона") { editing = true }
                            .buttonStyle(.secondary)
                            .padding(Spacing.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

/// Переключатель: вид (выпадающее меню), ⌘Tab или ⌥Tab, разрешение на превью.
struct SwitcherSettings: View {
    let module: WindowsModule
    @AppStorage(WindowSwitcher.styleKey) private var style = SwitcherStyle.row.rawValue
    @AppStorage(WindowSwitcher.commandTabKey) private var commandTab = true
    @State private var permitted = ThumbnailStore.permitted

    var body: some View {
        let tint = ModuleColor.windows.color
        VStack(alignment: .leading, spacing: Spacing.s) {
            Card {
                Row(String(localized: "Вид")) {
                    IconTile("square.grid.2x2", color: tint, size: 24)
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        Picker("", selection: $style) {
                            ForEach(SwitcherStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                        Button("Показать") { module.previewSwitcher(SwitcherStyle(rawValue: style) ?? .row) }
                            .buttonStyle(.secondary)
                    }
                }
                Row(String(localized: "Вместо ⌘Tab"), subtitle: commandTab ? String(localized: "Системный ⌘Tab вернётся, если перехват клавиш отключится") : String(localized: "Открывается по ⌥Tab, системный ⌘Tab как был")) {
                    IconTile("command", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: $commandTab).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                        .accessibilityLabel("Вместо ⌘Tab")
                }
            }
            if !permitted {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Image(systemName: "rectangle.dashed.badge.record").foregroundStyle(Palette.warning)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Без «Записи экрана» вместо превью окон — иконки приложений.")
                            .font(Typo.caption).foregroundStyle(Palette.textPrimary)
                        Button("Разрешить запись экрана") {
                            CGRequestScreenCaptureAccess()
                            permitted = ThumbnailStore.permitted
                        }
                        .buttonStyle(.secondary)
                    }
                }
                .padding(Spacing.m)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.warning.opacity(0.12)))
            }
        }
        .task {
            while !Task.isCancelled {
                permitted = ThumbnailStore.permitted
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Фокус за курсором: поднимать окно или нет, задержка.
struct FocusSettings: View {
    @AppStorage(FocusFollowsMouse.modeKey) private var mode = FocusFollowsMouse.Mode.raise.rawValue
    @AppStorage(FocusFollowsMouse.delayKey) private var delay = 0.18

    var body: some View {
        let tint = ModuleColor.windows.color
        Card {
            Row(String(localized: "Окно под курсором"), subtitle: mode == FocusFollowsMouse.Mode.noRaise.rawValue
                ? (SkyLight.available ? String(localized: "Ввод идёт в окно, а оно остаётся позади других") : String(localized: "На этой macOS недоступно — окно будет подниматься"))
                : String(localized: "Окно выходит поверх остальных")) {
                IconTile("square.stack.3d.up", color: tint, size: 24)
            } trailing: {
                Picker("", selection: $mode) {
                    ForEach(FocusFollowsMouse.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
            Row(String(localized: "Задержка"), subtitle: String(localized: "\(Int((delay * 1000).rounded())) мс — чтобы фокус не прыгал, когда курсор пролетает мимо")) {
                IconTile("timer", color: tint, size: 24)
            } trailing: {
                Slider(value: $delay, in: 0...0.6, step: 0.02).frame(width: 160)
                    .accessibilityLabel("Задержка фокуса")
            }
        }
    }
}
