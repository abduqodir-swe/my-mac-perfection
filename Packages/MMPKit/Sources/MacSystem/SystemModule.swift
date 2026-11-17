import AppKit
import Core
import SwiftUI
import os

/// «Система»: «Не спать» и мониторинг — процессор, память, сеть, батарея, заряд устройств.
/// В главном меню — карточка с графиками, в острове — вкладка «Система» и чашка у челки, пока Mac не спит.
public final class SystemModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "system", name: "Система",
        summary: "«Не спать» и мониторинг: процессор, память, сеть, батарея",
        symbol: "gauge.with.dots.needle.67percent", color: .system)

    let metrics = Metrics()
    lazy var awake = KeepAwake(metrics: metrics)
    private var log = Logger(subsystem: "system", category: "system")
    private var running = false

    public init() {}

    public var quickActions: [QuickAction] {
        [QuickAction(id: "system.awake", title: "Не спать", symbol: "cup.and.saucer.fill", color: .system) { [weak self] in
            self?.awake.toggle()
        }]
    }

    public var menuCard: AnyView? { running ? AnyView(SystemMenuCard(metrics: metrics, awake: awake)) : nil }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        awake.log = { [log] in log.notice("\($0, privacy: .public)") }
        running = true
        let m = metrics, a = awake
        IslandExtras.shared.addTab(IslandExtras.Tab(id: "system", symbol: "gauge.with.dots.needle.67percent", title: "Система", height: 112) {
            AnyView(SystemIslandTab(metrics: m, awake: a))
        })
        return .running
    }

    public func deactivate() {
        running = false
        awake.stop()
        IslandExtras.shared.removeTab("system")
    }

    public func settingsView() -> AnyView { AnyView(SystemSettings(awake: awake)) }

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
        default: log.notice("system: неизвестная команда \(arg, privacy: .public)")
        }
    }
}

struct SystemSettings: View {
    let awake: KeepAwake
    @AppStorage(KeepAwake.defaultKey) private var minutes = 60

    var body: some View {
        let tint = ModuleColor.system.color
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Не спать")
            Card {
                Row("Плитка «Не спать» включает", subtitle: "Остальные режимы — в карточке «Система» в главном меню") {
                    IconTile("cup.and.saucer.fill", color: tint, size: 24)
                } trailing: {
                    Picker("", selection: $minutes) {
                        ForEach(KeepAwake.durations, id: \.1) { title, m in Text(m == 0 ? "Пока не выключу" : "На \(title)").tag(m) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row("Экран тоже не гаснет", subtitle: "Иначе не засыпает только система, а экран гаснет как обычно") {
                    IconTile("display", color: tint, size: 24)
                } trailing: {
                    Toggle("", isOn: Binding(get: { awake.screen }, set: { awake.screen = $0 }))
                        .toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                }
            }
        }
    }
}
