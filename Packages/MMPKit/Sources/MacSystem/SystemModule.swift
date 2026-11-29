import AppKit
import Core
import SwiftUI
import os

/// «Система»: «Не спать» и мониторинг — процессор, память, сеть, батарея, заряд устройств.
/// В главном меню — карточка с графиками, в острове — вкладка «Система» и чашка у челки, пока Mac не спит.
public final class SystemModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "system", name: String(localized: "Система"),
        summary: String(localized: "«Не спать» и мониторинг: процессор, память, сеть, батарея"),
        symbol: "gauge.with.dots.needle.67percent", color: .system)

    let metrics = Metrics()
    lazy var awake = KeepAwake(metrics: metrics)
    let toggles = QuickToggles()
    let ports = Ports()
    let btSleep = BluetoothSleep()
    private var log = Logger(subsystem: "system", category: "system")
    private var running = false

    public init() {}

    public var quickActions: [QuickAction] {
        [QuickAction(id: "system.awake", title: String(localized: "Не спать"), symbol: "cup.and.saucer.fill", color: .system) { [weak self] in
            self?.awake.toggle()
        }]
    }

    public var menuCard: AnyView? {
        running ? AnyView(SystemMenuCard(metrics: metrics, awake: awake, toggles: toggles, ports: ports)) : nil
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        awake.log = { [log] in log.notice("\($0, privacy: .public)") }
        toggles.log = awake.log
        ports.log = awake.log
        btSleep.log = awake.log
        btSleep.start()
        toggles.refresh()
        running = true
        let m = metrics, a = awake
        IslandExtras.shared.addTab(IslandExtras.Tab(id: "system", symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Система"), height: 112) {
            AnyView(SystemIslandTab(metrics: m, awake: a))
        })
        SystemWidgets.register(metrics: metrics, awake: awake, toggles: toggles)
        SaverConfig.syncLanguage()
        return .running
    }

    public func deactivate() {
        running = false
        awake.stop()
        btSleep.stop()
        IslandExtras.shared.removeTab("system")
        SystemWidgets.unregister()
    }

    public func settingsView() -> AnyView { AnyView(SystemSettings(awake: awake, toggles: toggles)) }

    // MARK: Самопроверка

    /// sample | awake <минуты|app <bundle id>|busy|off> | screen on|off | state
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "sample":
            metrics.retain()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [m = metrics] in
                let b = m.battery
                log.notice("system: процессор \(Fmt.percent(m.cpu), privacy: .public), память \(Fmt.gb(m.memUsed), privacy: .public) из \(Fmt.gb(m.memTotal), privacy: .public) ГБ, сеть ↓\(Fmt.speed(m.netIn), privacy: .public) ↑\(Fmt.speed(m.netOut), privacy: .public), батарея \(b.map { "\($0.percent)% заряд=\($0.charging) сеть=\($0.onAC) мин=\($0.minutesLeft ?? -1) Вт=\($0.adapterWatts ?? -1) циклов=\($0.cycles ?? -1) здоровье=\($0.health ?? -1)" } ?? "нет", privacy: .public), устройства \(m.devices.map { "\($0.name) \($0.percent)%" }.joined(separator: ", "), privacy: .public), история \(m.cpuHistory.count)")
                m.release()
            }
        case "awake":
            guard p.count > 1 else { return }
            switch p[1] {
            case "off": awake.stop()
            case "busy": awake.start(.busy)
            case "app": if p.count > 2 { awake.start(.app(id: p[2], name: p[2])) }
            default: if let m = Int(p[1]) { awake.start(.timed(m > 0 ? Date().addingTimeInterval(TimeInterval(m * 60)) : nil)) }
            }
            log.notice("system: не спать — \(self.awake.describe, privacy: .public), у челки «\(self.awake.shortText, privacy: .public)»")
        case "screen": awake.screen = p.count > 1 && p[1] == "on"
        case "saver":
            // saver <стиль> [sec] [12] [full] — заставка в окне 960 × 540 (full — во весь экран); saver off; saver install
            let arg2 = p.count > 1 ? p[1] : ""
            if arg2 == "off" { SaverPreviewWindow.shared.close(); return }
            if arg2 == "install" { log.notice("saver: установка \(SaverInstaller.install()) состояние \(String(describing: SaverInstaller.state), privacy: .public)"); return }
            var cfg = SaverConfig.load()
            if let s = SaverStyle(rawValue: arg2) { cfg.style = s }
            cfg.seconds = p.contains("sec")
            if p.contains("12") { cfg.hour24 = false }
            if p.contains("full") { SaverPreviewWindow.shared.show(cfg, screens: [NSScreen.main].compactMap { $0 }) } else { SaverPreviewWindow.shared.showSmall(cfg) }
            log.notice("saver: окна \(SaverPreviewWindow.shared.windowNumbers.map(String.init).joined(separator: ","), privacy: .public)")
        case "toggles":
            toggles.refresh()
            log.notice("system: тумблеры \(QuickToggles.Kind.allCases.map { "\($0.rawValue)=\(self.toggles.state[$0].map { $0 ? "вкл" : "выкл" } ?? "нет доступа")" }.joined(separator: " "), privacy: .public)")
        case "portkill":
            // portkill <порт> — завершить того, кто слушает (для самопроверки на своём тестовом сервере)
            guard p.count > 1, let port = Int(p[1]) else { return }
            Task {
                let l = await Task.detached { Ports.scan() }.value
                guard let item = l.first(where: { $0.port == port }) else { log.notice("system: :\(port) никто не слушает"); return }
                self.ports.terminate(item)
                try? await Task.sleep(for: .seconds(2.5))
                log.notice("system: :\(port) после завершения жив=\(kill(item.pid, 0) == 0)")
            }
        case "ports":
            Task.detached {
                let l = Ports.scan()
                log.notice("system: портов \(l.count): \(l.prefix(12).map { ":\($0.port) \($0.command) \($0.local ? "lo" : "all")" }.joined(separator: ", "), privacy: .public)")
            }
        default: log.notice("system: неизвестная команда \(arg, privacy: .public)")
        }
    }
}

struct SystemSettings: View {
    let awake: KeepAwake
    let toggles: QuickToggles
    @AppStorage(KeepAwake.defaultKey) private var minutes = 60
    @AppStorage(BluetoothSleep.key) private var btSleep = false
    @State private var shown = Set(QuickToggles.shown)

    var body: some View {
        let tint = ModuleColor.system.color
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel(String(localized: "Не спать"))
            Card {
                Row(String(localized: "Плитка «Не спать» включает"), subtitle: String(localized: "Остальные режимы — в карточке «Система» в главном меню")) {
                    IconTile("cup.and.saucer.fill", color: tint, size: 24)
                } trailing: {
                    Picker("", selection: $minutes) {
                        ForEach(KeepAwake.durations, id: \.1) { title, m in Text(m == 0 ? String(localized: "Пока не выключу") : String(localized: "На \(title)")).tag(m) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row(String(localized: "Экран тоже не гаснет"), subtitle: String(localized: "И не включается заставка, поэтому экран не блокируется. Иначе не засыпает только система, а экран гаснет как обычно")) {
                    IconTile("display", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: Binding(get: { awake.screen }, set: { awake.screen = $0 }))
                        .toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                }
            }
            SaverSettings()
            SectionLabel(String(localized: "Сон")).padding(.top, Spacing.m)
            Card {
                Row(String(localized: "Выключать Bluetooth во сне"), subtitle: String(localized: "Mac заснул — Bluetooth выключен, проснулся — снова включён. Будить Mac Bluetooth-клавиатурой или мышью тогда не выйдет")) {
                    IconTile("moon.zzz", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: $btSleep).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                        .onChange(of: btSleep) { _, on in if on { Task { await BluetoothAccess.request() } } }
                }
            }
            SectionLabel(String(localized: "Менюбар")).padding(.top, Spacing.m)
            Card {
                Row(String(localized: "Значки в менюбаре"), subtitle: String(localized: "Какие приложения показывают значки — выбирается в настройках macOS")) {
                    IconTile("menubar.rectangle", color: tint, size: 24)
                } trailing: {
                    Button("Открыть") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") { NSWorkspace.shared.open(u) }
                    }
                    .buttonStyle(.secondary)
                }
            }
            SectionLabel(String(localized: "Быстрые тумблеры в главном меню")).padding(.top, Spacing.m)
            Card {
                ForEach(QuickToggles.Kind.allCases) { k in
                    Row(k.longTitle) { IconTile(k.symbol, color: tint, size: 24) } trailing: {
                        Toggle("", isOn: Binding(get: { shown.contains(k) }, set: { on in
                            if on { shown.insert(k) } else { shown.remove(k) }
                            QuickToggles.shown = QuickToggles.Kind.allCases.filter { shown.contains($0) }
                        }))
                        .toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                    }
                }
            }
        }
    }
}
