import AppKit
import Core
import SwiftUI
import os

/// «Система»: «Не спать» и мониторинг — процессор, память, сеть, батарея, заряд устройств.
/// В главном меню — карточка с графиками, в острове — вкладка «Система» и чашка у челки, пока Mac не спит.
public final class SystemModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "system", name: String(localized: "Система"),
        summary: String(localized: "Не спать, мониторинг, заставка, порты"),
        symbol: "gauge.with.dots.needle.67percent", color: .system)

    let metrics = Metrics()
    lazy var awake = KeepAwake(metrics: metrics)
    lazy var toggles: QuickToggles = {
        let t = QuickToggles()
        t.awake = awake
        return t
    }()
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
        MicGuard.shared.log = awake.log
        MicGuard.shared.start()
        toggles.refresh()
        running = true
        let m = metrics, a = awake
        IslandExtras.shared.addTab(IslandExtras.Tab(id: "system", symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Система"), height: 112) {
            AnyView(SystemIslandTab(metrics: m, awake: a))
        })
        SystemWidgets.register(metrics: metrics, awake: awake, toggles: toggles, ports: ports)
        SaverConfig.syncLanguage()
        // Установленная заставка старее той, что внутри приложения (например, без английских слов), —
        // обновить сразу, чтобы она говорила на языке приложения без кнопки «Обновить».
        if SaverInstaller.state == .outdated { SaverInstaller.install() }
        // Запрет сна с прошлого запуска (сбой, принудительный выход) не должен остаться висеть.
        LidAwake.cleanupAtLaunch()
        return .running
    }

    public func deactivate() {
        running = false
        awake.stop()
        btSleep.stop()
        MicGuard.shared.stop()
        IslandExtras.shared.removeTab("system")
        SystemWidgets.unregister()
        // Замеры — стоп полностью, даже если чей-то retain остался.
        metrics.stopAll()
    }

    public func settingsView() -> AnyView { AnyView(SystemSettings(awake: awake, toggles: toggles)) }

    // MARK: Самопроверка

    /// sample | awake <минуты|app <bundle id>|busy|off> | screen on|off | lid | state
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "mic":
            // mic off | on — тумблер «Микрофон» (тишина на всех входах)
            MicGuard.shared.set(off: p.count > 1 && p[1] == "off")
            toggles.refresh()
        case "islandtoggles":
            // islandtoggles dark,wifi,mute,… | reset — набор тумблеров виджета острова
            if p.count > 1, p[1] != "reset" {
                QuickToggles.island = p[1].split(separator: ",").compactMap { QuickToggles.Kind(rawValue: String($0)) }
            } else {
                UserDefaults.standard.removeObject(forKey: QuickToggles.islandKey)
            }
            toggles.refresh()
        case "sample":
            metrics.retain()
            metrics.retainDevices()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [m = metrics] in
                let b = m.battery
                log.notice("system: процессор \(Fmt.percent(m.cpu), privacy: .public), память \(Fmt.gb(m.memUsed), privacy: .public) из \(Fmt.gb(m.memTotal), privacy: .public) ГБ, сеть ↓\(Fmt.speed(m.netIn), privacy: .public) ↑\(Fmt.speed(m.netOut), privacy: .public), батарея \(b.map { "\($0.percent)% заряд=\($0.charging) сеть=\($0.onAC) мин=\($0.minutesLeft ?? -1) Вт=\($0.adapterWatts ?? -1) циклов=\($0.cycles ?? -1) здоровье=\($0.health ?? -1)" } ?? "нет", privacy: .public), устройства \(m.devices.map { "\($0.name) \($0.percent)%" }.joined(separator: ", "), privacy: .public), история \(m.cpuHistory.count)")
                m.release()
                m.releaseDevices()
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
        case "lid":
            // lid — состояние режима с закрытой крышкой (переключать — только из настроек: там пароль)
            let a = awake
            DispatchQueue.global().async {
                let disabled = LidAwake.sleepDisabled
                DispatchQueue.main.async {
                    log.notice("system: крышка=\(LidAwake.hasLid) правило=\(LidAwake.ruleInstalled) переключатель=\(a.lid) не спать=\(a.active) SleepDisabled=\(disabled)")
                }
            }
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
    @State private var island = QuickToggles.island

    var body: some View {
        Group {
            SettingsSection(String(localized: "Не спать")) {
                Row(String(localized: "Длительность по умолчанию")) { EmptyView() } trailing: {
                    Picker("", selection: $minutes) {
                        ForEach(KeepAwake.durations, id: \.1) { title, m in Text(m == 0 ? String(localized: "Пока не выключу") : String(localized: "На \(title)")).tag(m) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                if LidAwake.hasLid {
                    LidRow(awake: awake)
                }
                Row(String(localized: "Не гасить экран"), subtitle: String(localized: "Заставка и блокировка тоже не включатся")) { EmptyView() } trailing: {
                    Toggle("", isOn: Binding(get: { awake.screen }, set: { awake.screen = $0 }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                }
            }
            SaverSettings()
            SettingsSection(String(localized: "Сон")) {
                Row(String(localized: "Выключать Bluetooth во сне"), subtitle: String(localized: "Mac не разбудить Bluetooth-клавиатурой")) { EmptyView() } trailing: {
                    Toggle("", isOn: $btSleep).toggleStyle(TintedToggleStyle()).labelsHidden()
                        .onChange(of: btSleep) { _, on in if on { Task { await BluetoothAccess.request() } } }
                }
            }
            SettingsSection(String(localized: "Строка меню")) {
                Row(String(localized: "Значки в строке меню"), subtitle: String(localized: "Выбираются в Системных настройках")) { EmptyView() } trailing: {
                    Button("Открыть") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") { NSWorkspace.shared.open(u) }
                    }
                    .buttonStyle(.secondary)
                }
            }
            SettingsSection(String(localized: "Тумблеры в главном меню")) {
                ForEach(QuickToggles.Kind.allCases) { k in
                    Row(k.longTitle) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { shown.contains(k) }, set: { on in
                            if on { shown.insert(k) } else { shown.remove(k) }
                            QuickToggles.shown = QuickToggles.Kind.allCases.filter { shown.contains($0) }
                        }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                    }
                }
            }
            SettingsSection(String(localized: "Тумблеры в острове"),
                            footer: String(localized: "До восьми, в порядке включения. Выбрать можно и правым щелчком по виджету.")) {
                ForEach(QuickToggles.Kind.allCases) { k in
                    let on = island.contains(k)
                    Row(k.longTitle, subtitle: on ? String(localized: "\((island.firstIndex(of: k) ?? 0) + 1)-й") : nil) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { on }, set: { _ in
                            QuickToggles.toggleInIsland(k)
                            island = QuickToggles.island
                        }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                        .disabled(!on && island.count >= QuickToggles.islandLimit)
                    }
                }
            }
        }
    }
}

/// «И с закрытой крышкой»: при первом включении — один раз пароль администратора.
private struct LidRow: View {
    let awake: KeepAwake
    @State private var asking = false

    var body: some View {
        Row(String(localized: "И с закрытой крышкой"),
            subtitle: String(localized: "Можно закрыть ноутбук и убрать в сумку — задачи продолжат работать. Сам выключится при заряде \(KeepAwake.lidBatteryFloor)% или перегреве.")) {
            EmptyView()
        } trailing: {
            Toggle("", isOn: Binding(get: { awake.lid }, set: { on in
                guard on else { awake.lid = false; return }
                if LidAwake.ruleInstalled { awake.lid = true; return }
                asking = true
                // Окно пароля — после того как отрисуется переключатель.
                DispatchQueue.main.async {
                    awake.lid = LidAwake.installRule()
                    asking = false
                }
            }))
            .toggleStyle(TintedToggleStyle()).labelsHidden()
            .disabled(asking)
        }
    }
}
