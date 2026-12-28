import AppKit
import Core
import SwiftUI
import os

/// Вид переключателя — выбирается в настройках.
enum SwitcherStyle: String, CaseIterable, Identifiable {
    case row, island, grid, carousel
    var id: String { rawValue }

    var title: String {
        switch self {
        case .row: String(localized: "Ряд")
        case .island: String(localized: "Остров")
        case .grid: String(localized: "Сетка")
        case .carousel: String(localized: "Карусель")
        }
    }
}

@Observable final class SwitcherModel {
    nonisolated deinit {}
    var style: SwitcherStyle = .row
    var items: [SwitcherItem] = []
    var selected = 0
    var thumbs: [CGWindowID: NSImage] = [:]
    var visible = false
    /// Размер экрана, на котором открыт переключатель.
    var size: CGSize = .zero
    /// Вырез в координатах окна (начало сверху слева) — для вида «Остров».
    var notch: CGRect = .zero
    @ObservationIgnored var onHover: (Int) -> Void = { _ in }
    @ObservationIgnored var onClick: (Int) -> Void = { _ in }
    @ObservationIgnored var onCancel: () -> Void = {}

    var current: SwitcherItem? { items.indices.contains(selected) ? items[selected] : nil }
    /// Окно по индексу или nil: после W/Q список короче, а SwiftUI ещё может перерисовать старую карточку.
    func item(_ i: Int) -> SwitcherItem? { items.indices.contains(i) ? items[i] : nil }

    /// Окна по приложениям (вид «Сетка»): индексы в `items`, порядок — по первому окну приложения.
    var groups: [[Int]] {
        var order: [pid_t] = []
        var map: [pid_t: [Int]] = [:]
        for (i, it) in items.enumerated() {
            if map[it.pid] == nil { order.append(it.pid) }
            map[it.pid, default: []].append(i)
        }
        return order.map { map[$0]! }
    }
}

/// Переключатель окон вместо ⌘Tab (или по ⌥Tab): держишь модификатор, Tab — дальше, ⇧Tab — назад,
/// отпустил — окно впереди. Быстрое нажатие без задержки — сразу к прошлому окну, панель не показывается.
/// Пока открыт: стрелки, Esc — отмена, Return — выбрать, W — закрыть окно, Q — завершить приложение, мышь — навести и щёлкнуть.
final class WindowSwitcher {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("switcher.enabled")
    static let styleKey = ModuleDefaults(moduleID: "windows").key("switcher.style")
    static let commandTabKey = ModuleDefaults(moduleID: "windows").key("switcher.commandTab")

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var style: SwitcherStyle { SwitcherStyle(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .row }
    /// Вместо системного ⌘Tab; иначе — ⌥Tab.
    static var replacesCommandTab: Bool { UserDefaults.standard.bool(forKey: commandTabKey) }

    static let showDelay: TimeInterval = 0.12
    static let level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)

    let model = SwitcherModel()
    private let log: Logger
    private let thumbs: ThumbnailStore
    private var panel: NSPanel?
    private(set) var active = false
    var isOpen: Bool { active }
    /// Показ из настроек: клавиши не перехватываем, окно не переключаем.
    private var previewing = false
    private var loaded = false
    private var pendingSteps = 0
    private var swallowTabUp = false
    private var showWork: DispatchWorkItem?
    private var previewWork: [DispatchWorkItem] = []
    private var trigger: CGEventFlags = .maskCommand
    /// Съёмка превью ждёт показа панели: при быстром переключении панель не появляется, снимать незачем.
    private var pendingThumbs: (() -> Void)?

    init(log: Logger) {
        self.log = log
        thumbs = ThumbnailStore(log: log)
        model.onHover = { [weak self] i in self?.select(i) }
        model.onClick = { [weak self] i in self?.select(i); self?.commit() }
        model.onCancel = { [weak self] in self?.cancel() }
    }

    // MARK: Клавиши (из перехватчика, на главном потоке, решение — сразу)

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        guard Self.isEnabled else { return .pass }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        switch type {
        case .keyDown:
            let mod: CGEventFlags = Self.replacesCommandTab ? .maskCommand : .maskAlternate
            let other: CGEventFlags = Self.replacesCommandTab ? [.maskControl, .maskAlternate] : [.maskControl, .maskCommand]
            if code == 48, flags.contains(mod), flags.isDisjoint(with: other) {
                swallowTabUp = true
                let back = flags.contains(.maskShift)
                if active { DispatchQueue.main.async { self.step(back ? -1 : 1) } } else { begin(trigger: mod, back: back) }
                return .swallow
            }
            guard active, !previewing else { return .pass }
            DispatchQueue.main.async { self.key(code, shift: flags.contains(.maskShift)) }
            return .swallow
        case .keyUp:
            if code == 48, swallowTabUp { swallowTabUp = false; return .swallow }
            return active && !previewing ? .swallow : .pass
        case .flagsChanged:
            if active, !previewing, !flags.contains(trigger) { DispatchQueue.main.async { self.commit() } }
            return .pass
        default:
            return .pass
        }
    }

    private func key(_ code: Int64, shift: Bool) {
        switch code {
        case 53: cancel()
        case 123: step(-1)
        case 124: step(1)
        case 126: jumpGroup(-1)
        case 125: jumpGroup(1)
        case 50: step(shift ? 1 : -1)
        case 36, 76: commit()
        case 13: closeSelected()
        case 12: quitSelected()
        default: break
        }
    }

    // MARK: Ход

    private func begin(trigger mod: CGEventFlags, back: Bool) {
        if previewing { hide() }
        active = true
        loaded = false
        trigger = mod
        pendingSteps = back ? -1 : 1
        // Список окон — следом, не в перехватчике (AX может отвечать сотни миллисекунд).
        DispatchQueue.main.async { [weak self] in self?.load() }
        let work = DispatchWorkItem { [weak self] in self?.show() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
    }

    private func load(style: SwitcherStyle = WindowSwitcher.style, thumbnails: Bool = true) {
        let items = WindowCatalog.list()
        thumbs.prune(keeping: Set(items.map(\.id)))
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            model.style = style
            model.items = items
            model.thumbs = thumbnails ? thumbs.cache : [:]
            model.selected = 0
            if let screen {
                model.size = screen.frame.size
                let n = screen.islandNotch.rect
                model.notch = CGRect(x: n.minX - screen.frame.minX, y: 0, width: n.width, height: n.height)
            }
        }
        loaded = true
        step(pendingSteps)
        pendingSteps = 0
        pendingThumbs = nil
        if thumbnails {
            let shoot = { [weak self] in
                guard let self else { return }
                self.thumbs.refresh(items, maxPixel: style == .carousel ? 900 : 560) { [weak self] id, img in
                    guard let self, self.active else { return }
                    withAnimation(.easeOut(duration: 0.15)) { self.model.thumbs[id] = img }
                }
            }
            // Панель уже на экране — снимаем сразу, иначе — когда появится.
            if model.visible { shoot() } else { pendingThumbs = shoot }
        }
        log.info("Переключатель: окон \(items.count), на других столах \(items.filter(\.otherSpace).count), свёрнутых \(items.filter(\.minimized).count)")
    }

    private func show() {
        guard active, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(screen.frame, display: false)
        // «Ряд» и «Сетка» — плашки и следуют виду всплывающих окон; «Остров» и «Карусель» всегда тёмные.
        panel.appearance = model.style == .row || model.style == .grid ? PanelStyle.appearance : NSAppearance(named: .darkAqua)
        panel.orderFrontRegardless()
        withAnimation(model.style == .row || model.style == .grid ? Springs.panel : Springs.island) { model.visible = true }
        if let shoot = pendingThumbs {
            pendingThumbs = nil
            shoot()
        }
    }

    private func hide() {
        showWork?.cancel()
        showWork = nil
        previewWork.forEach { $0.cancel() }
        previewWork = []
        pendingThumbs = nil
        thumbs.cancel()
        active = false
        previewing = false
        // Уходит быстрее, чем появляется. Остров сворачивается своей пружиной (форма растёт из выреза).
        let exit: Animation = switch model.style {
        case .row, .grid: .easeOut(duration: 0.1)
        case .carousel: .easeOut(duration: 0.14)
        case .island: Springs.island
        }
        withAnimation(exit) { model.visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
        }
    }

    func step(_ d: Int) {
        guard d != 0 else { return }
        guard loaded else { pendingSteps += d; return }
        let n = model.items.count
        guard n > 0 else { return }
        withAnimation(selectionMotion) {
            model.selected = ((model.selected + d) % n + n) % n
        }
    }

    private func select(_ i: Int) {
        guard model.items.indices.contains(i), model.selected != i else { return }
        withAnimation(selectionMotion) { model.selected = i }
    }

    /// Выбор бегает по Tab десятки раз в день: в «Ряду» и «Сетке» рамка переходит сразу, без анимации.
    /// Карусель и остров двигают сами превью — там движение и есть состояние.
    private var selectionMotion: Animation? {
        model.style == .row || model.style == .grid ? nil : .spring(response: 0.3, dampingFraction: 0.86)
    }

    /// Вверх/вниз — к соседнему приложению (в «Сетке» — строке).
    private func jumpGroup(_ d: Int) {
        let groups = model.groups
        guard let g = groups.firstIndex(where: { $0.contains(model.selected) }) else { return }
        let pos = groups[g].firstIndex(of: model.selected) ?? 0
        let next = groups[((g + d) % groups.count + groups.count) % groups.count]
        select(next[min(pos, next.count - 1)])
    }

    func commit() {
        guard active else { return }
        if !loaded { load() }
        let item = previewing ? nil : model.current
        hide()
        guard let item else { return }
        WindowCatalog.focus(item)
        log.info("Переключатель: \(item.bundleID ?? "?", privacy: .public)")
    }

    func cancel() {
        guard active else { return }
        hide()
    }

    private func closeSelected() {
        guard let item = model.current else { return }
        WindowCatalog.close(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.reload() }
    }

    private func quitSelected() {
        guard let item = model.current else { return }
        WindowCatalog.quit(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reload() }
    }

    /// После закрытия окна или выхода приложения — обновить список, оставив выбор рядом.
    private func reload() {
        guard active else { return }
        let keep = model.selected
        let items = WindowCatalog.list()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            model.items = items
            model.selected = min(keep, max(items.count - 1, 0))
        }
    }

    // MARK: Показ из настроек

    /// Открыть без клавиш: выбор пробегает по окнам, затем закрывается, ничего не переключая.
    func preview(_ style: SwitcherStyle, hold: Bool = false) {
        if active { hide() }
        active = true
        previewing = true
        trigger = []
        // Самопроверка (hold) — без снимков: на них чужие окна, а снимок переключателя уходит в лог проверки.
        load(style: style, thumbnails: !hold)
        show()
        guard !hold else { return }
        var work: [DispatchWorkItem] = []
        for i in 0..<min(5, max(model.items.count - 1, 0)) {
            let w = DispatchWorkItem { [weak self] in self?.step(1) }
            work.append(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 + Double(i) * 0.5, execute: w)
        }
        let end = DispatchWorkItem { [weak self] in self?.hide() }
        work.append(end)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(work.count) * 0.5, execute: end)
        previewWork = work
    }

    var debugWindowNumber: Int { panel?.windowNumber ?? 0 }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = Self.level
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: SwitcherRootView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}
