import Core
import SwiftUI

/// Виджеты «Системы» для «Главной» острова.
enum SystemWidgets {
    static func register(metrics: Metrics, awake: KeepAwake, toggles: QuickToggles) {
        let tint = ModuleColor.system.color
        let x = IslandExtras.shared
        x.addWidget(.init(id: "system.metrics", symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Процессор и память"), tint: tint, tab: "system",
                          glance: { metricsGlance(metrics) }, watch: { $0 ? metrics.retain() : metrics.release() }) {
            AnyView(MetricsWidget(metrics: metrics, size: $0))
        })
        x.addWidget(.init(id: "system.devices", symbol: "battery.75percent", title: String(localized: "Заряд устройств"), tint: Color(hex: 0x4ADE80),
                          glance: { devicesGlance(metrics) }, watch: { $0 ? metrics.retain() : metrics.release() }, glanceTab: "system") {
            AnyView(DeviceRingsWidget(metrics: metrics, size: $0))
        })
        x.addWidget(.init(id: "system.awake", symbol: "cup.and.saucer.fill", title: String(localized: "Не спать"), tint: Color(hex: 0xFBBF24),
                          glance: { .init(value: awake.active ? awake.shortText : String(localized: "Выкл"),
                                          detail: awake.active ? (awake.screen ? String(localized: "Экран не гаснет · \(awake.describe)") : String(localized: "Экран гаснет · \(awake.describe)")) : String(localized: "Mac засыпает как обычно"),
                                          progress: awake.active ? (awake.screen ? 1 : 0.5) : 0, relevance: awake.active ? 30 : 0) },
                          tap: { awake.cycle() }) {
            AnyView(AwakeWidget(awake: awake, size: $0))
        })
        x.addWidget(.init(id: "system.toggles", symbol: "switch.2", title: String(localized: "Тумблеры"), tint: tint,
                          glance: { .init(value: QuickToggles.shown.prefix(4).map { (toggles.state[$0] ?? false) ? "●" : "○" }.joined(separator: " "),
                                          detail: QuickToggles.shown.prefix(4).map(\.title).joined(separator: ", ")) }, glanceTab: "system") {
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
        for id in ["system.metrics", "system.devices", "system.awake", "system.toggles"] { IslandExtras.shared.removeWidget(id) }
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
                    column(String(localized: "Процессор"), Fmt.percent(metrics.cpu), metrics.cpuHistory, Color(hex: 0x60A5FA))
                    column(String(localized: "Память"), Fmt.percent(metrics.memTotal > 0 ? Double(metrics.memUsed) / Double(metrics.memTotal) : 0), metrics.memHistory, Color(hex: 0xC084FC))
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    column(String(localized: "Процессор"), Fmt.percent(metrics.cpu), metrics.cpuHistory, Color(hex: 0x60A5FA))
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
        .onAppear { metrics.retain() }
        .onDisappear { metrics.release() }
    }

    private struct Ring: View {
        let item: Item

        var body: some View {
            let p = Double(item.percent) / 100
            let color = item.percent > 50 ? Color(hex: 0x4ADE80) : (item.percent > 20 ? Color(hex: 0xFACC15) : Color(hex: 0xF87171))
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !item.charging)) { ctx in
                let spin = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                ZStack {
                    Circle().stroke(color.opacity(0.18), lineWidth: 4.5)
                    Circle().trim(from: 0, to: max(p, 0.02))
                        .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: color.opacity(0.5), radius: 4)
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
                    Circle().fill(on ? Color(hex: 0xFBBF24) : Color.white.opacity(0.1)).frame(width: 50, height: 50)
                        .shadow(color: Color(hex: 0xFBBF24).opacity(on ? 0.55 : 0), radius: 10)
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
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            // Экран тоже: не гаснет, без заставки и блокировки.
            Button { awake.screen.toggle(); Haptics.tap() } label: {
                Image(systemName: awake.screen ? "display" : "display.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(awake.screen ? Color(hex: 0xFBBF24) : Palette.textSecondary)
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

/// Тумблеры: в узком — четыре квадратом, в широком — в ряд.
private struct TogglesWidget: View {
    let toggles: QuickToggles
    let size: CGSize

    var body: some View {
        let kinds = Array(QuickToggles.shown.prefix(4))
        let cols = size.width > 200 ? 4 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
            ForEach(kinds) { k in
                let on = toggles.state[k] ?? false
                Button { toggles.toggle(k); Haptics.tap() } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            Circle().fill(on ? Color.white : Color.white.opacity(0.1)).frame(width: 34, height: 34)
                            if toggles.busy == k {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: k.symbol).font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(on ? Color.black.opacity(0.85) : Palette.textPrimary)
                            }
                        }
                        if cols == 4 {
                            Text(k.title).font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(k.title)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { toggles.refresh() }
    }
}
