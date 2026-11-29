import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

extension KeyboardShortcuts.Name {
    static let appMenu = Self("launcher.toggle")
}

/// «Меню приложений»: всё установленное на весь экран, как старое меню приложений macOS.
/// Открывается сведением 4–5 пальцев (системное окно приложений при этом не открывается), закрывается разведением,
/// esc или щелчком мимо.
public final class LauncherModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "launcher", name: String(localized: "Меню приложений"),
        summary: String(localized: "Все приложения на весь экран — сведением пальцев, как раньше"),
        symbol: "square.grid.3x3.fill", color: .launcher, permissions: [.accessibility])

    static let gestureKey = ModuleDefaults(moduleID: "launcher").key("gesture")
    static var gestureOn: Bool { UserDefaults.standard.object(forKey: gestureKey) as? Bool ?? true }

    private var log = Logger(subsystem: "launcher", category: "launcher")
    let window = MenuWindow()
    private let pinch = PinchWatcher()
    private var running = false
    /// Текущий жест открывает (true) или закрывает (false) меню.
    private var gestureOpens = true
    private static var hotkeyRegistered = false

    public init() {}

    public var hotkeys: [HotkeyItem] { [HotkeyItem(.appMenu, String(localized: "Меню приложений"))] }

    public var quickActions: [QuickAction] {
        [QuickAction(id: "launcher.open", title: String(localized: "Меню"), symbol: "square.grid.3x3.fill", color: .launcher) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.window.show() }
        }]
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        running = true
        window.model.log = { [log] in log.notice("\($0, privacy: .public)") }
        window.onVisibility = { [weak self] open in self?.pinch.setMenuOpen(open) }
        pinch.onGesture = { [weak self] p, phase, v in self?.gesture(p, phase, v) }
        if !Self.hotkeyRegistered {
            Self.hotkeyRegistered = true
            KeyboardShortcuts.onKeyDown(for: .appMenu) { [weak self] in if self?.running == true { self?.window.toggle() } }
        }
        Hotkeys.enable(hotkeys.map(\.name))
        if Self.gestureOn { pinch.start() }
        guard !Self.gestureOn || pinch.running else { return .limited(String(localized: "Жест не работает — нужен «Универсальный доступ»")) }
        return .running
    }

    public func deactivate() {
        running = false
        pinch.stop()
        Hotkeys.disable(hotkeys.map(\.name))
        window.close()
    }

    func setGesture(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.gestureKey)
        if on, running { pinch.start() } else { pinch.stop() }
    }

    /// Ход жеста: сводят — меню проявляется вслед за пальцами; разводят — уходит.
    /// На ходе ~0,55 меню открыто полностью (как было у системы).
    private func gesture(_ p: Double, _ phase: PinchWatcher.Phase, _ v: Double) {
        if phase == .began {
            gestureOpens = !window.visible
            if gestureOpens { window.show(interactive: true) }
        }
        let t = min(abs(p) / 0.55, 1)
        if gestureOpens {
            guard p >= 0 || phase == .ended else { window.setReveal(0); return }
            if phase == .ended {
                // Довели больше трети или быстро свели — открыть; иначе — назад.
                window.settle(open: window.model.reveal > 0.35 || v > 1)
            } else {
                window.setReveal(max(p, 0) / 0.55)
            }
        } else {
            if phase == .ended {
                window.settle(open: !(window.model.reveal < 0.7 || v < -1))
            } else {
                window.setReveal(1 - (p < 0 ? t : 0))
            }
        }
    }

    public func settingsView() -> AnyView {
        AnyView(LauncherSettings(model: window.model, gesture: { [weak self] in self?.setGesture($0) }, open: { [weak self] in self?.window.show() }))
    }

    // MARK: Самопроверка

    /// open | close | style <classic|glass|recent> | page <n> | search <текст> | pinch <0…1> | spread | win | state
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "open": window.show()
        case "close": window.close()
        case "style": if p.count > 1, let s = MenuStyle(rawValue: p[1]) { window.model.setStyle(s) }
        case "page": if p.count > 1, let n = Int(p[1]) { window.model.page = n }
        case "search": window.model.query = p.dropFirst().joined(separator: " ")
        case "pinch":
            // pinch 0.3 — показать меню на этом ходе, как посреди жеста (без конца)
            let v = p.count > 1 ? Double(p[1]) ?? 0.5 : 0.5
            if !window.visible { window.show(interactive: true) }
            window.setReveal(v / 0.55)
        case "settle": window.settle(open: p.count < 2 || p[1] != "cancel")
        case "folder": window.model.openFolder = window.model.pages.flatMap { $0 }.compactMap { if case let .folder(f) = $0 { f } else { nil } }.first
        case "backup":
            // backup | restore — сохранить и вернуть раскладку автора вокруг самопроверки
            try? FileManager.default.removeItem(at: MenuLayout.file.appendingPathExtension("bak"))
            try? FileManager.default.copyItem(at: MenuLayout.file, to: MenuLayout.file.appendingPathExtension("bak"))
            log.notice("menu: раскладка сохранена")
        case "restore":
            try? FileManager.default.removeItem(at: MenuLayout.file)
            try? FileManager.default.moveItem(at: MenuLayout.file.appendingPathExtension("bak"), to: MenuLayout.file)
            window.model.reloadLayout()
            log.notice("menu: раскладка возвращена")
        case "dragsim":
            // dragsim <откуда (номер в общем порядке)> <клетка на текущей странице> [center] — протащить, как мышью
            guard p.count >= 3, let from = Int(p[1]), let cell = Int(p[2]) else { return }
            let m = window.model
            let entry = m.layout.flat[from]
            let g = m.gridFrame, cols = m.grid.cols, rows = m.grid.rows
            let cw = g.width / CGFloat(cols), rh = g.height / CGFloat(rows)
            let col = cell % cols, row = cell / cols
            let pt = p.count > 3 ? CGPoint(x: g.minX + (CGFloat(col) + 0.5) * cw, y: g.minY + CGFloat(row) * rh + rh * 0.42)
                                 : CGPoint(x: g.minX + CGFloat(col) * cw + cw * 0.08, y: g.minY + (CGFloat(row) + 0.5) * rh)
            m.dragChanged(entry, CGPoint(x: pt.x + 20, y: pt.y + 20))
            m.dragChanged(entry, pt)
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                m.dragChanged(entry, pt)
                log.notice("menu: тащу \(entry.id, privacy: .public) → цель \(m.drag?.target ?? -1) папка \(m.drag?.combine ?? "-", privacy: .public)")
                if p.last != "hold" { m.dragEnded() }
                log.notice("menu: первые: \(m.layout.flat.prefix(10).map { e -> String in if case let .folder(f) = e { return "[\(f.name): \(f.apps.count)]" }; return m.app(e.id)?.name ?? e.id }.joined(separator: ", "), privacy: .public)")
            }
        case "drop": window.model.dragEnded()
        case "rename":
            // rename <новое имя> — переименовать открытую папку
            if let f = window.model.openFolder { window.model.renameFolder(f.id, p.dropFirst().joined(separator: " ")) }
        case "takeout":
            // takeout — достать первое приложение из открытой папки
            if let f = window.model.openFolder, let a = f.apps.first { window.model.takeOut(a, from: f.id) }
            log.notice("menu: в папке \(self.window.model.openFolder?.apps.count ?? 0)")
        case "win": log.notice("menu: окно \(self.window.windowNumber) видно \(self.window.visible)")
        case "state":
            let m = window.model
            log.notice("menu: вид \(m.style.rawValue, privacy: .public) сетка \(m.grid.cols)×\(m.grid.rows) страниц \(m.pages.count) страница \(m.page) скрыто \(m.hiddenCount) жест \(self.pinch.running)")
        default: log.notice("menu: неизвестная команда \(arg, privacy: .public)")
        }
    }
}

struct LauncherSettings: View {
    let model: MenuModel
    let gesture: (Bool) -> Void
    let open: () -> Void
    @State private var style = MenuStyle.classic
    @State private var gestureOn = LauncherModule.gestureOn
    @State private var hidden = 0

    var body: some View {
        let tint = ModuleColor.launcher.color
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel(String(localized: "Меню приложений"))
            Card {
                Row(String(localized: "Вид")) { IconTile("square.grid.3x3", color: tint, size: 24) } trailing: {
                    Picker("", selection: $style) {
                        ForEach(MenuStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .onChange(of: style) { _, s in model.setStyle(s) }
                }
                Row(String(localized: "Сведение 4–5 пальцев"), subtitle: String(localized: "Открывает это меню вместо системного окна приложений; разведение — закрывает")) {
                    IconTile("hand.pinch", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: $gestureOn).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                        .onChange(of: gestureOn) { _, on in gesture(on) }
                }
                Row(String(localized: "Сочетание клавиш")) { IconTile("keyboard", color: tint, size: 24) } trailing: {
                    HotkeyField(.appMenu)
                }
                Row(String(localized: "Скрытые приложения"), subtitle: hidden > 0 ? String(localized: "Скрыто: \(hidden)") : String(localized: "Правый щелчок по значку — «Скрыть из меню»")) {
                    IconTile("eye.slash", color: tint, size: 24)
                } trailing: {
                    if hidden > 0 { Button("Вернуть все") { model.unhideAll(); hidden = 0 }.buttonStyle(.secondary) }
                }
                Row(String(localized: "Раскладка"), subtitle: String(localized: "Вернуть порядок по имени, утилиты — в папке «Другие»")) {
                    IconTile("arrow.counterclockwise", color: tint, size: 24)
                } trailing: {
                    Button("Сбросить") { model.resetLayout() }.buttonStyle(.secondary)
                }
                Row(String(localized: "Открыть меню")) { IconTile("square.grid.3x3.fill", color: tint, size: 24) } trailing: {
                    Button("Открыть") { open() }.buttonStyle(.secondary)
                }
            }
        }
        .onAppear {
            style = model.style
            hidden = model.hiddenCount
        }
    }
}
