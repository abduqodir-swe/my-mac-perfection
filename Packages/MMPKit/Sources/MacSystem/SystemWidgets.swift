import Core
import SwiftUI

/// Виджеты «Системы» для «Главной» острова.
enum SystemWidgets {
    static func register(metrics: Metrics, awake: KeepAwake, toggles: QuickToggles, ports: Ports) {
        registerDock(ports: ports)
        let tint = ModuleColor.system.color
        let x = IslandExtras.shared
        x.addWidget(.init(id: "system.metrics", symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Процессор и память"), tint: tint, tab: "system",
                          glance: { metricsGlance(metrics) }, watch: { $0 ? metrics.retainGlance() : metrics.releaseGlance() }) {
            AnyView(MetricsWidget(metrics: metrics, size: $0))
        })
        x.addWidget(.init(id: "system.devices", symbol: "battery.75percent", title: String(localized: "Заряд устройств"), tint: tint,
                          glance: { devicesGlance(metrics) }, watch: { on in
                              // Сводке хватает замера раз в 3 с; заряд устройств — пока сводку видно.
                              if on { metrics.retainGlance(); metrics.retainDevices() } else { metrics.releaseGlance(); metrics.releaseDevices() }
                          }, glanceTab: "system") {
            AnyView(DeviceRingsWidget(metrics: metrics, size: $0))
        })
        x.addWidget(.init(id: "system.awake", symbol: "cup.and.saucer.fill", title: String(localized: "Не спать"), tint: tint,
                          glance: { .init(value: awake.active ? awake.shortText : String(localized: "Выкл"),
                                          detail: awake.active ? (awake.screen ? String(localized: "Экран не гаснет · \(awake.describe)") : String(localized: "Экран гаснет · \(awake.describe)")) : String(localized: "Mac засыпает как обычно"),
                                          progress: awake.active ? (awake.screen ? 1 : 0.5) : 0, relevance: awake.active ? 30 : 0) },
                          tap: { awake.cycle() }) {
            AnyView(AwakeWidget(awake: awake, size: $0))
        })
        x.addWidget(.init(id: "system.mic", symbol: "mic.fill", title: String(localized: "Микрофон"), tint: tint,
                          glance: {
                              let muted = MicState.shared.muted
                              return .init(value: muted ? String(localized: "Выкл") : String(localized: "Вкл"),
                                           detail: muted ? String(localized: "Микрофон выключен") : String(localized: "Микрофон работает"),
                                           progress: muted ? 1 : 0, relevance: muted ? 40 : 0)
                          },
                          tap: {
                              MicGuard.shared.set(off: !MicGuard.shared.isOff)
                              toggles.refresh()
                          }) {
            AnyView(MicWidget(toggles: toggles, size: $0))
        })
        x.addWidget(.init(id: "system.toggles", symbol: "switch.2", title: String(localized: "Тумблеры"), tint: tint,
                          glance: { .init(value: QuickToggles.island.prefix(4).map { (toggles.state[$0] ?? false) ? "●" : "○" }.joined(separator: " "),
                                          detail: QuickToggles.island.prefix(4).map(\.title).joined(separator: ", ")) }, glanceTab: "system") {
            AnyView(TogglesWidget(toggles: toggles, size: $0))
        })
    }

    static func metricsGlance(_ m: Metrics) -> IslandExtras.Glance {
        let mem = m.memTotal > 0 ? Double(m.memUsed) / Double(m.memTotal) : 0
        return .init(value: String(localized: "ЦП \(Fmt.percent(m.cpu))"), detail: String(localized: "Память \(Fmt.gb(m.memUsed)) из \(Fmt.gb(m.memTotal)) ГБ"), progress: m.cpu,
                     relevance: m.cpu > 0.85 ? 45 : 0 + mem * 0)
    }

    static func devicesGlance(_ m: Metrics) -> IslandExtras.Glance {
        var parts: [String] = []
        if let b = m.battery { parts.append("Mac \(b.percent)%") }
        parts += m.devices.prefix(2).map { "\($0.name) \($0.percent)%" }
        let low = ([m.battery?.percent].compactMap { $0 } + m.devices.map(\.percent)).min() ?? 100
        return .init(value: parts.first ?? String(localized: "Нет устройств"), detail: parts.dropFirst().joined(separator: " · "),
                     progress: m.battery.map { Double($0.percent) / 100 }, relevance: low <= 15 ? 60 : 0)
    }

    static func unregister() {
        for id in ["system.metrics", "system.devices", "system.awake", "system.mic", "system.toggles"] { IslandExtras.shared.removeWidget(id) }
        DockExtras.shared.remove("system.ports")
        stopPortsWatch()
    }
}

// MARK: Серверы в Доке

extension SystemWidgets {
    nonisolated(unsafe) static var portsTimer: Timer?
    nonisolated(unsafe) static var portsObservers: [NSObjectProtocol] = []

    /// Сервер разработки — обычно процесс из терминала, событий о нём нет: перепроверяем раз в 10 с,
    /// а запуск и закрытие приложений проверяем сразу.
    static func startPortsWatch(_ ports: Ports) {
        stopPortsWatch()
        ports.refresh()
        let t = Timer(timeInterval: 10, repeats: true) { _ in MainActor.assumeIsolated { ports.refresh() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        portsTimer = t
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            portsObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ports.refresh() }
            })
        }
    }

    static func stopPortsWatch() {
        portsTimer?.invalidate()
        portsTimer = nil
        for o in portsObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        portsObservers = []
    }

    /// Порты разработки: кто слушает на этом Mac (свои процессы), открыть в браузере или остановить.
    static func registerDock(ports: Ports) {
        DockExtras.shared.add(.init(
            id: "system.ports", title: String(localized: "Серверы"), symbol: "server.rack", tint: .green, group: .developer,
            cardSize: CGSize(width: 320, height: 220),
            watch: { on in
                if on { startPortsWatch(ports) } else { stopPortsWatch() }
            },
            face: {
                let l = devPorts(ports)
                return .init(symbol: "server.rack", tint: .green,
                             value: l.isEmpty ? String(localized: "Серверов нет") : String(localized: "Запущено: \(l.count)"),
                             label: l.isEmpty ? String(localized: "Порты свободны") : l.prefix(3).map { "localhost:\($0.port)" }.joined(separator: " · "),
                             active: !l.isEmpty)
            },
            card: { AnyView(PortsDockCard(ports: ports)) }))
    }

    /// Службы macOS, которые слушают порты сами (AirPlay и т. п.): не серверы разработки, останавливать нельзя.
    static let systemCommands: Set<String> = ["ControlCenter", "rapportd", "sharingd", "identityservicesd", "remoted", "launchd",
                                               "UserEventAgent", "AirPlayXPCHelper", "mDNSResponder"]

    /// Порты, похожие на серверы разработки: свои процессы, без системных служб.
    static func devPorts(_ ports: Ports) -> [ListeningPort] {
        var seen = Set<Int>()
        return ports.list.filter {
            $0.port >= 1024 && $0.port < 49152 && !systemCommands.contains($0.command)
                && !(ports.app(for: $0)?.bundleIdentifier?.hasPrefix("com.apple.") ?? false)
                && seen.insert($0.port).inserted
        }.sorted { $0.port < $1.port }
    }
}

private struct PortsDockCard: View {
    let ports: Ports

    var body: some View {
        content.onAppear { ports.refresh() }
    }

    @ViewBuilder private var content: some View {
        let l = SystemWidgets.devPorts(ports)
        if l.isEmpty {
            Text(String(localized: "Ничего не слушает порты разработки"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(l) { p in
                        HStack(spacing: 8) {
                            Circle().fill(Color.green).frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: "localhost:\(p.port)").font(.system(size: 12, weight: .medium, design: .monospaced))
                                Text(ports.name(for: p)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Button { if let u = URL(string: "http://localhost:\(p.port)") { NSWorkspace.shared.open(u) } } label: {
                                Image(systemName: "safari")
                            }
                            .buttonStyle(.plain).help(String(localized: "Открыть в браузере"))
                            Button { ports.terminate(p) } label: { Image(systemName: "stop.fill") }
                                .buttonStyle(.plain).help(String(localized: "Остановить"))
                        }
                    }
                }
            }
        }
    }
}

/// Процессор и память: число и живой график.
private struct MetricsWidget: View {
    let metrics: Metrics
    let size: CGSize

    var body: some View {
        let wide = size.width > 140
        Group {
            if wide {
                HStack(spacing: 10) {
                    column(String(localized: "Процессор"), Fmt.percent(metrics.cpu), metrics.cpuHistory, MetricKind.cpu.color)
                    column(String(localized: "Память"), Fmt.percent(metrics.memTotal > 0 ? Double(metrics.memUsed) / Double(metrics.memTotal) : 0), metrics.memHistory, MetricKind.memory.color)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    column(String(localized: "Процессор"), Fmt.percent(metrics.cpu), metrics.cpuHistory, MetricKind.cpu.color)
                    HStack(spacing: 4) {
                        Text("Память").font(.system(size: 10)).foregroundStyle(Palette.textSecondary)
                        Spacer()
                        Text(String(localized: "\(Fmt.gb(metrics.memUsed)) ГБ")).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                    }
                }
            }
        }
        .padding(12)
        .onAppear { metrics.retain() }
        .onDisappear { metrics.release() }
    }

    private func column(_ title: String, _ value: String, _ hist: [Double], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
                .animation(.spring(response: 0.4), value: value)
            Sparkline(values: hist, sampledAt: metrics.sampledAt, color: color).frame(height: 30)
        }
    }
}

/// Заряд Mac и устройств кольцами; у заряжающегося по кольцу бежит блик.
private struct DeviceRingsWidget: View {
    let metrics: Metrics
    let size: CGSize

    struct Item: Identifiable {
        let id: String
        let symbol: String
        let percent: Int
        let charging: Bool
    }

    var body: some View {
        let items: [Item] = (metrics.battery.map { [Item(id: "mac", symbol: "laptopcomputer", percent: $0.percent, charging: $0.charging)] } ?? [])
            + metrics.devices.map { Item(id: $0.id, symbol: $0.symbol, percent: $0.percent, charging: false) }
        let count = size.width > 200 ? 4 : (size.width > 140 ? 3 : 2)
        let d: CGFloat = count == 3 ? 38 : (count == 4 ? 46 : 42)
        HStack(spacing: 10) {
            if items.isEmpty {
                Text("Нет устройств").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            }
            ForEach(items.prefix(count)) { item in
                VStack(spacing: 5) {
                    Ring(item: item).frame(width: d, height: d)
                    Text("\(item.percent)%").font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                        .contentTransition(.numericText(value: Double(item.percent)))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { metrics.retain(); metrics.retainDevices() }
        .onDisappear { metrics.release(); metrics.releaseDevices() }
    }

    private struct Ring: View {
        let item: Item

        var body: some View {
            let p = Double(item.percent) / 100
            // Цвет говорит об уровне заряда: норма, мало, совсем мало.
            let color = item.percent > 50 ? Palette.success : (item.percent > 20 ? Palette.warning : Palette.danger)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !item.charging)) { ctx in
                let spin = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                ZStack {
                    Circle().stroke(color.opacity(0.18), lineWidth: 4.5)
                    Circle().trim(from: 0, to: max(p, 0.02))
                        .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if item.charging {
                        Circle().trim(from: 0, to: max(p, 0.02))
                            .stroke(AngularGradient(colors: [.clear, .white.opacity(0.85), .clear], center: .center,
                                                    startAngle: .degrees(spin * 360 - 40), endAngle: .degrees(spin * 360 + 40)),
                                    style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    Image(systemName: item.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.textPrimary)
                    if item.charging {
                        Image(systemName: "bolt.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(color)
                            .offset(y: 13)
                    }
                }
            }
        }
    }
}

/// «Не спать»: чашка; пока Mac не спит — над ней идёт пар.
private struct AwakeWidget: View {
    let awake: KeepAwake
    let size: CGSize

    var body: some View {
        let on = awake.active
        Button { awake.toggle(); Haptics.tap() } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Включено — белый круг, как у тумблеров.
                    Circle().fill(on ? Color.white : Color.white.opacity(0.1)).frame(width: 50, height: 50)
                    Image(systemName: "cup.and.saucer.fill").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(on ? Color.black.opacity(0.8) : Palette.textPrimary)
                        .offset(y: 3)
                    if on { Steam().frame(width: 22, height: 14).offset(y: -12) }
                }
                Text(on ? awake.shortText : String(localized: "Не спать")).font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .overlay(alignment: .topTrailing) {
            // Экран тоже: не гаснет, без заставки и блокировки.
            Button { awake.screen.toggle(); Haptics.tap() } label: {
                Image(systemName: awake.screen ? "display" : "display.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(awake.screen ? Palette.textPrimary : Palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(awake.screen ? 0.12 : 0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(awake.screen ? String(localized: "Экран не гаснет и не блокируется") : String(localized: "Экран гаснет как обычно"))
            .padding(6)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.65), value: on)
    }

    private struct Steam: View {
        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                Canvas { g, s in
                    for i in 0..<3 {
                        let x0 = s.width * (0.25 + 0.25 * Double(i))
                        let ph = (t * 0.8 + Double(i) * 0.33).truncatingRemainder(dividingBy: 1)
                        var p = Path()
                        for k in 0...10 {
                            let u = Double(k) / 10
                            let y = s.height * (1 - u) - ph * 4
                            let x = x0 + sin(u * 6 + t * 3 + Double(i)) * 2
                            if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        g.stroke(p, with: .color(.black.opacity(0.55 * (1 - ph))), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    }
                }
            }
        }
    }
}

/// «Микрофон»: одно нажатие глушит или возвращает все входы.
private struct MicWidget: View {
    let toggles: QuickToggles
    let size: CGSize

    var body: some View {
        let muted = MicState.shared.muted
        Button {
            MicGuard.shared.set(off: !MicGuard.shared.isOff)
            toggles.refresh()
            Haptics.tap()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(muted ? Palette.danger : Color.white.opacity(0.1)).frame(width: 50, height: 50)
                    Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(muted ? Color.white : Palette.textPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(muted ? String(localized: "Выкл") : String(localized: "Микрофон"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(muted ? Palette.danger : Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: muted)
    }
}

/// Тумблеры острова: свой набор до восьми. Узкий виджет — сетка 2 или 3 в ряд (до шести), широкий — по 4 в ряд
/// с подписями. Правый щелчок — выбрать тумблеры.
private struct TogglesWidget: View {
    let toggles: QuickToggles
    let size: CGSize
    @State private var version = 0

    var body: some View {
        let _ = version
        let all = QuickToggles.island
        let wide = size.width > 200
        let kinds = Array(all.prefix(wide ? 8 : 6))
        let cols = wide ? 4 : (kinds.count > 4 ? 3 : 2)
        let circle: CGFloat = wide || kinds.count <= 4 ? 34 : 30
        Group {
            if kinds.isEmpty {
                Label("Выбери тумблеры", systemImage: "switch.2")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: wide ? 8 : 6) {
                    ForEach(kinds) { k in
                        let on = toggles.state[k] ?? false
                        Button { toggles.toggle(k); Haptics.tap() } label: {
                            VStack(spacing: 3) {
                                ZStack {
                                    Circle().fill(on ? Color.white : Color.white.opacity(0.1)).frame(width: circle, height: circle)
                                    if toggles.busy == k {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: k.symbol).font(.system(size: circle * 0.38, weight: .semibold))
                                            .foregroundStyle(on ? Color.black.opacity(0.85) : Palette.textPrimary)
                                    }
                                }
                                if wide {
                                    Text(k.title).font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.7)
                                }
                            }
                        }
                        .buttonStyle(PressScaleStyle())
                        .help(k.title)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Section(String(localized: "Тумблеры в острове")) {
                ForEach(QuickToggles.Kind.allCases) { k in
                    let on = all.contains(k)
                    Button {
                        QuickToggles.toggleInIsland(k)
                        version += 1
                        toggles.refresh()
                    } label: {
                        if on { Label(k.longTitle, systemImage: "checkmark") } else { Text(k.longTitle) }
                    }
                    .disabled(!on && all.count >= QuickToggles.islandLimit)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { toggles.refresh() }
    }
}
