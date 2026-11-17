import AppKit
import Core
import SwiftUI

private let sysTint = ModuleColor.system.color

enum MetricKind: String, CaseIterable, Identifiable {
    case cpu, memory, network, battery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: "Процессор"
        case .memory: "Память"
        case .network: "Сеть"
        case .battery: "Батарея"
        }
    }
    var color: Color {
        switch self {
        case .cpu: Color(hex: 0x60A5FA)
        case .memory: Color(hex: 0xC084FC)
        case .network: Color(hex: 0x4ADE80)
        case .battery: Color(hex: 0xFACC15)
        }
    }
}

enum Fmt {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func gb(_ b: UInt64) -> String { String(format: "%.1f", Double(b) / 1_073_741_824).replacingOccurrences(of: ".", with: ",") }
    static func speed(_ bps: Double) -> String {
        if bps < 1000 { return "\(Int(bps)) Б/с" }
        if bps < 1_000_000 { return "\(Int(bps / 1000)) КБ/с" }
        return String(format: "%.1f МБ/с", bps / 1_000_000).replacingOccurrences(of: ".", with: ",")
    }
    static func minutes(_ m: Int) -> String { m >= 60 ? "\(m / 60) ч \(m % 60) мин" : "\(m) мин" }
}

/// Живой график: история за минуту плавно едет влево между замерами (без рывков раз в секунду).
struct Sparkline: View {
    let values: [Double]
    let sampledAt: Date
    let color: Color
    /// Масштаб: nil — по максимуму истории (сеть), иначе 0…max.
    var maxValue: Double? = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            Canvas { g, size in
                guard values.count > 1 else { return }
                let n = Metrics.historyLength
                let top = maxValue ?? max(values.max() ?? 1, 1)
                let dx = size.width / CGFloat(n - 2)
                let phase = CGFloat(min(max(ctx.date.timeIntervalSince(sampledAt), 0), 1))
                let start = CGFloat(n - values.count) * dx - phase * dx
                func pt(_ i: Int) -> CGPoint {
                    let v = min(max(values[i] / top, 0), 1)
                    return CGPoint(x: start + CGFloat(i) * dx, y: size.height - 2 - CGFloat(v) * (size.height - 4))
                }
                var line = Path()
                line.move(to: pt(0))
                for i in 1..<values.count {
                    // Сглаживание: середины отрезков — плавная кривая без изломов.
                    let a = pt(i - 1), b = pt(i)
                    line.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
                line.addLine(to: pt(values.count - 1))
                var area = line
                area.addLine(to: CGPoint(x: pt(values.count - 1).x, y: size.height))
                area.addLine(to: CGPoint(x: pt(0).x, y: size.height))
                area.closeSubpath()
                g.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.32), color.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                g.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
        .clipped()
    }
}

/// Плитка показателя: цифра крупно, подпись, живой график.
struct MetricTile: View {
    let metrics: Metrics
    let kind: MetricKind
    @State private var details = false

    var body: some View {
        Button { details.toggle() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
                Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
                Sparkline(values: history, sampledAt: metrics.sampledAt, color: kind.color, maxValue: kind == .network ? nil : 1)
                    .frame(height: 26)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $details, arrowEdge: .trailing) {
            MetricDetails(metrics: metrics, kind: kind).frame(width: 260).padding(Spacing.m)
                .onAppear { metrics.retainDetails() }
                .onDisappear { metrics.releaseDetails() }
        }
    }

    private var history: [Double] {
        switch kind {
        case .cpu: metrics.cpuHistory
        case .memory: metrics.memHistory
        case .network: metrics.netHistory
        case .battery: metrics.batteryHistory
        }
    }

    private var value: String {
        switch kind {
        case .cpu: return Fmt.percent(metrics.cpu)
        case .memory: return "\(Fmt.gb(metrics.memUsed)) из \(Fmt.gb(metrics.memTotal)) ГБ"
        case .network: return "↓ \(Fmt.speed(metrics.netIn))"
        case .battery:
            guard let b = metrics.battery else { return "От сети" }
            return "\(b.percent)%" + (b.charging ? " · заряжается" : b.onAC ? " · от сети" : "")
        }
    }
}

/// Подробности по плитке.
struct MetricDetails: View {
    let metrics: Metrics
    let kind: MetricKind

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kind.title).font(Typo.panelTitle)
            switch kind {
            case .cpu:
                row("Загрузка", Fmt.percent(metrics.cpu))
                Text("Больше всех").font(Typo.caption).foregroundStyle(Palette.textSecondary).padding(.top, 4)
                ForEach(Array(metrics.topProcesses.enumerated()), id: \.offset) { _, p in
                    row(p.name, String(format: "%.0f%%", p.cpu))
                }
            case .memory:
                row("Занято", "\(Fmt.gb(metrics.memUsed)) ГБ")
                row("Всего", "\(Fmt.gb(metrics.memTotal)) ГБ")
                row("Свободно", "\(Fmt.gb(metrics.memTotal > metrics.memUsed ? metrics.memTotal - metrics.memUsed : 0)) ГБ")
            case .network:
                row("Загрузка ↓", Fmt.speed(metrics.netIn))
                row("Отдача ↑", Fmt.speed(metrics.netOut))
            case .battery:
                if let b = metrics.battery {
                    row("Заряд", "\(b.percent)%")
                    row("Питание", b.charging ? "Заряжается" : b.onAC ? "От сети" : "От батареи")
                    if let m = b.minutesLeft { row(b.charging ? "До полной" : "Хватит на", Fmt.minutes(m)) }
                    if let w = b.adapterWatts { row("Адаптер", "\(w) Вт") }
                    if let c = b.cycles { row("Циклов", "\(c)") }
                    if let h = b.health { row("Здоровье", "\(h)%") }
                } else {
                    Text("Батареи нет").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                if !metrics.devices.isEmpty {
                    Text("Устройства").font(Typo.caption).foregroundStyle(Palette.textSecondary).padding(.top, 4)
                    ForEach(metrics.devices) { d in row(d.name, "\(d.percent)%", symbol: d.symbol) }
                }
            }
        }
    }

    private func row(_ k: String, _ v: String, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).foregroundStyle(Palette.textSecondary).frame(width: 16) }
            Text(k).font(Typo.body).lineLimit(1)
            Spacer()
            Text(v).font(Typo.numeric).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// «Не спать» одной строкой: состояние, выбор режима, включить/выключить.
struct KeepAwakeRow: View {
    let awake: KeepAwake

    var body: some View {
        HStack(spacing: 10) {
            IconTile("cup.and.saucer.fill", color: sysTint, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Не спать").font(Typo.body)
                Text(awake.active ? awake.describe : "Выключено").font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            Menu {
                ForEach(KeepAwake.durations, id: \.1) { title, m in
                    Button(m == 0 ? "Пока не выключу" : "На \(title)") {
                        awake.start(.timed(m > 0 ? Date().addingTimeInterval(TimeInterval(m * 60)) : nil))
                    }
                }
                Menu("Пока работает приложение") {
                    ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0 != .current }
                        .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }, id: \.processIdentifier) { app in
                        Button(app.localizedName ?? "?") {
                            if let id = app.bundleIdentifier { awake.start(.app(id: id, name: app.localizedName ?? id)) }
                        }
                    }
                }
                Button("Пока занят процессор или сеть") { awake.start(.busy) }
                Divider()
                Toggle("Экран тоже не гаснет", isOn: Binding(get: { awake.screen }, set: { awake.screen = $0 }))
                if awake.active { Divider(); Button("Выключить") { awake.stop() } }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Palette.textSecondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Toggle("", isOn: Binding(get: { awake.active }, set: { $0 ? awake.startDefault() : awake.stop() }))
                .toggleStyle(TintedToggleStyle(tint: sysTint)).labelsHidden()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.fill))
    }
}

/// Карточка модуля в главном меню: «Не спать» и четыре плитки 2 × 2. Замеры — только пока меню на экране.
struct SystemMenuCard: View {
    let metrics: Metrics
    let awake: KeepAwake
    @Environment(\.panelVisible) private var visible
    @State private var retained = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Система")
            KeepAwakeRow(awake: awake)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Spacing.s), GridItem(.flexible())], spacing: Spacing.s) {
                ForEach(MetricKind.allCases) { MetricTile(metrics: metrics, kind: $0) }
            }
        }
        .onAppear { sync(visible) }
        .onChange(of: visible) { _, v in sync(v) }
        .onDisappear { sync(false) }
    }

    private func sync(_ on: Bool) {
        guard on != retained else { return }
        retained = on
        if on { metrics.retain() } else { metrics.release() }
    }
}

/// Вкладка «Система» в острове: четыре показателя с графиками, заряд устройств, «Не спать».
struct SystemIslandTab: View {
    let metrics: Metrics
    let awake: KeepAwake

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(MetricKind.allCases) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k.title).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.textSecondary)
                        Text(short(k)).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                            .lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
                        Sparkline(values: hist(k), sampledAt: metrics.sampledAt, color: k.color, maxValue: k == .network ? nil : 1)
                            .frame(height: 34)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 8) {
                Button {
                    awake.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cup.and.saucer.fill")
                        Text(awake.active ? "Не спать · \(awake.shortText)" : "Не спать")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(awake.active ? Color.black.opacity(0.85) : Palette.textPrimary)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(awake.active ? sysTint : Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                Spacer()
                ForEach(metrics.devices.prefix(3)) { d in
                    HStack(spacing: 4) {
                        Image(systemName: d.symbol)
                        Text("\(d.percent)%").monospacedDigit()
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(d.percent <= 20 ? Palette.danger : Palette.textSecondary)
                    .help(d.name)
                }
            }
        }
        .onAppear { metrics.retain() }
        .onDisappear { metrics.release() }
    }

    private func hist(_ k: MetricKind) -> [Double] {
        switch k {
        case .cpu: metrics.cpuHistory
        case .memory: metrics.memHistory
        case .network: metrics.netHistory
        case .battery: metrics.batteryHistory
        }
    }

    private func short(_ k: MetricKind) -> String {
        switch k {
        case .cpu: Fmt.percent(metrics.cpu)
        case .memory: "\(Fmt.gb(metrics.memUsed)) ГБ"
        case .network: "↓ \(Fmt.speed(metrics.netIn))"
        case .battery: metrics.battery.map { "\($0.percent)%\($0.charging ? " ⚡︎" : "")" } ?? "сеть"
        }
    }
}
