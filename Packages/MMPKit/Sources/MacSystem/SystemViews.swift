import AppKit
import Core
import SwiftUI

enum MetricKind: String, CaseIterable, Identifiable {
    case cpu, memory, network, battery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: String(localized: "Процессор")
        case .memory: String(localized: "Память")
        case .network: String(localized: "Сеть")
        case .battery: String(localized: "Батарея")
        }
    }

    /// Название в узкой плитке «Пульта».
    var shortTitle: String { self == .cpu ? String(localized: "ЦП") : title }
    /// Свой цвет у каждого графика, приглушённый: четыре плитки рядом не должны пестрить.
    var color: Color {
        switch self {
        case .cpu: Color(hex: 0x7FA6D6)
        case .memory: Color(hex: 0xA996CC)
        case .network: Color(hex: 0x7DB894)
        case .battery: Color(hex: 0xCDB46E)
        }
    }
}

enum Fmt {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    /// Десятичный разделитель — по языку интерфейса: «1,5» по-русски, «1.5» по-английски.
    private static var comma: String { AppLanguage.current == .en ? "." : "," }
    static func gb(_ b: UInt64) -> String { String(format: "%.1f", Double(b) / 1_073_741_824).replacingOccurrences(of: ".", with: comma) }
    static func speed(_ bps: Double) -> String {
        if bps < 1000 { return String(localized: "\(Int(bps)) Б/с") }
        if bps < 1_000_000 { return String(localized: "\(Int(bps / 1000)) КБ/с") }
        let mb = String(format: "%.1f", bps / 1_000_000).replacingOccurrences(of: ".", with: comma)
        return String(localized: "\(mb) МБ/с")
    }
    static func minutes(_ m: Int) -> String { m >= 60 ? String(localized: "\(m / 60) ч \(m % 60) мин") : String(localized: "\(m) мин") }
}

/// Живой график: история за минуту плавно едет влево между замерами (без рывков раз в секунду).
/// Линия строится раз на замер; секундный сдвиг на шаг — анимация смещения, без перерисовки холста каждый кадр.
struct Sparkline: View {
    let values: [Double]
    let sampledAt: Date
    let color: Color
    /// Масштаб: nil — по максимуму истории (сеть), иначе 0…max.
    var maxValue: Double? = 1
    @Environment(\.panelVisible) private var visible
    /// Счётчик замеров: каждый замер — сдвиг на шаг за секунду.
    @State private var tick: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let n = Metrics.historyLength
            let dx = geo.size.width / CGFloat(n - 2)
            // Холст шире на шаг: самая новая точка сначала за правым краем и въезжает за секунду.
            Canvas { g, size in
                guard values.count > 1 else { return }
                let top = maxValue ?? max(values.max() ?? 1, 1)
                let start = CGFloat(n - values.count) * dx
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
                g.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.18), color.opacity(0)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                g.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
            .frame(width: geo.size.width + dx, height: geo.size.height)
            .modifier(SparkSlide(tick: tick, target: tick, dx: dx))
        }
        .clipped()
        .onChange(of: sampledAt) {
            // Невидимый график (меню спрятано) не анимируем.
            if visible { withAnimation(.linear(duration: 1)) { tick += 1 } } else { tick += 1 }
        }
    }
}

/// Сдвиг графика: сразу после замера — на месте, за секунду — на шаг влево.
private struct SparkSlide: GeometryEffect {
    var tick: CGFloat
    /// Куда идёт анимация (не анимируется): сколько шага ещё осталось проехать.
    let target: CGFloat
    let dx: CGFloat
    nonisolated var animatableData: CGFloat {
        get { tick }
        set { tick = newValue }
    }
    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        let left = min(max(target - tick, 0), 1)
        return ProjectionTransform(CGAffineTransform(translationX: -(1 - left) * dx, y: 0))
    }
}

/// Плитка показателя: цифра крупно, подпись, живой график.
struct MetricTile: View {
    let metrics: Metrics
    let kind: MetricKind
    /// Узкая плитка «Пульта»: короткое название и цифра, график — в подробностях.
    var compact = false
    @State private var details = false
    @State private var hover = false

    var body: some View {
        Button { details.toggle() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(compact ? kind.shortTitle : kind.title).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: compact ? 13 : 15, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.8).contentTransition(.numericText())
                    // Питание батареи значком рядом с цифрой, а не словом: цифре хватает места.
                    if let power { Image(systemName: power).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                if !compact {
                    Sparkline(values: history, sampledAt: metrics.sampledAt, color: kind.color, maxValue: kind == .network ? nil : 1)
                        .frame(height: 26)
                }
            }
            .padding(compact ? 8 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(hover || details ? Palette.fillStrong : Palette.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(String(localized: "Подробнее"))
        .popover(isPresented: $details, arrowEdge: .trailing) {
            MetricDetails(metrics: metrics, kind: kind).frame(width: 260).padding(Spacing.m)
                .onAppear { metrics.retainDetails(); if kind == .battery { metrics.retainDevices() } }
                .onDisappear { metrics.releaseDetails(); if kind == .battery { metrics.releaseDevices() } }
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
        case .memory:
            if compact { return String(localized: "\(Fmt.gb(metrics.memUsed)) ГБ") }
            return String(localized: "\(Fmt.gb(metrics.memUsed)) из \(Fmt.gb(metrics.memTotal)) ГБ")
        case .network: return compact ? Fmt.speed(metrics.netIn) : "↓ \(Fmt.speed(metrics.netIn))"
        case .battery:
            guard let b = metrics.battery else { return String(localized: "От сети") }
            return "\(b.percent)%"
        }
    }

    /// Значок питания у батареи: молния, пока заряжается, вилка, когда от сети.
    private var power: String? {
        guard kind == .battery, let b = metrics.battery else { return nil }
        if b.charging { return "bolt.fill" }
        return b.onAC ? "powerplug.fill" : nil
    }

    private var spoken: String {
        guard kind == .battery, let b = metrics.battery else { return "\(kind.title), \(value)" }
        if b.charging { return String(localized: "\(b.percent)% · заряжается") }
        if b.onAC { return String(localized: "\(b.percent)% · от сети") }
        return "\(kind.title), \(value)"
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
                row(String(localized: "Загрузка"), Fmt.percent(metrics.cpu))
                Text("Больше всех").font(Typo.caption).foregroundStyle(Palette.textSecondary).padding(.top, 4)
                ForEach(Array(metrics.topProcesses.enumerated()), id: \.offset) { _, p in
                    row(p.name, String(format: "%.0f%%", p.cpu))
                }
            case .memory:
                row(String(localized: "Занято"), String(localized: "\(Fmt.gb(metrics.memUsed)) ГБ"))
                row(String(localized: "Всего"), String(localized: "\(Fmt.gb(metrics.memTotal)) ГБ"))
                row(String(localized: "Свободно"), String(localized: "\(Fmt.gb(metrics.memTotal > metrics.memUsed ? metrics.memTotal - metrics.memUsed : 0)) ГБ"))
            case .network:
                row(String(localized: "Загрузка ↓"), Fmt.speed(metrics.netIn))
                row(String(localized: "Отдача ↑"), Fmt.speed(metrics.netOut))
            case .battery:
                if let b = metrics.battery {
                    row(String(localized: "Заряд"), "\(b.percent)%")
                    row(String(localized: "Питание"), b.charging ? String(localized: "Заряжается") : b.onAC ? String(localized: "От сети") : String(localized: "От батареи"))
                    if let m = b.minutesLeft { row(b.charging ? String(localized: "До полной") : String(localized: "Хватит на"), Fmt.minutes(m)) }
                    if let w = b.adapterWatts { row(String(localized: "Адаптер"), String(localized: "\(w) Вт")) }
                    if let c = b.cycles { row(String(localized: "Циклов"), "\(c)") }
                    if let h = b.health { row(String(localized: "battery.health", defaultValue: "Здоровье"), "\(h)%") }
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
            RowGlyph("cup.and.saucer")
            VStack(alignment: .leading, spacing: 1) {
                Text("Не спать").font(Typo.body)
                Text(awake.active ? awake.describe : String(localized: "Выключено")).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            Menu {
                KeepAwakeModes(awake: awake)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Palette.textSecondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(String(localized: "Режимы"))
            Toggle("", isOn: Binding(get: { awake.active }, set: { $0 ? awake.startDefault() : awake.stop() }))
                .toggleStyle(TintedToggleStyle()).labelsHidden()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.fill))
    }
}

/// Режимы «Не спать»: меню у строки и контекстное меню у кружка в «Пульте».
struct KeepAwakeModes: View {
    let awake: KeepAwake

    var body: some View {
        ForEach(KeepAwake.durations, id: \.1) { title, m in
            Button(m == 0 ? String(localized: "Пока не выключу") : String(localized: "На \(title)")) {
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
        Toggle("Не гасить экран", isOn: Binding(get: { awake.screen }, set: { awake.screen = $0 }))
        if awake.active { Divider(); Button("Выключить") { awake.stop() } }
    }
}

/// Карточка модуля в главном меню: «Не спать» и четыре плитки 2 × 2. Замеры — только пока меню на экране.
struct SystemMenuCard: View {
    let metrics: Metrics
    let awake: KeepAwake
    let toggles: QuickToggles
    let ports: Ports
    @Environment(\.panelVisible) private var visible
    @Environment(\.mainMenuLayout) private var layout
    @State private var retained = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            switch layout {
            case .console:
                // «Пульт»: «Не спать» — кружок среди тумблеров (режимы — правым щелчком), показатели одной строкой.
                ToggleGrid(toggles: toggles, awake: awake)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(MetricKind.allCases) { MetricTile(metrics: metrics, kind: $0, compact: true) }
                }
            case .tabs:
                if !QuickToggles.shown.isEmpty { ToggleGrid(toggles: toggles) }
                KeepAwakeRow(awake: awake)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Spacing.s), GridItem(.flexible())], spacing: Spacing.s) {
                    ForEach(MetricKind.allCases) { MetricTile(metrics: metrics, kind: $0) }
                }
            }
            PortsRow(ports: ports)
        }
        .onAppear { sync(visible) }
        .onChange(of: visible) { _, v in sync(v) }
        .onDisappear { sync(false) }
    }

    private func sync(_ on: Bool) {
        // Меню открыли — состояние тумблеров могли поменять в системе.
        if on { toggles.refresh() }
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
                        Text(awake.active ? String(localized: "Не спать · \(awake.shortText)") : String(localized: "Не спать"))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(awake.active ? Color.black.opacity(0.85) : Palette.textPrimary)
                    .padding(.horizontal, 10).frame(height: 24)
                    // Включено — белая капсула, как включённый тумблер.
                    .background(Capsule().fill(awake.active ? Color.white : Palette.fillStrong))
                }
                .buttonStyle(PressScaleStyle())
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
        .onAppear { metrics.retain(); metrics.retainDevices() }
        .onDisappear { metrics.release(); metrics.releaseDevices() }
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
        case .memory: String(localized: "\(Fmt.gb(metrics.memUsed)) ГБ")
        case .network: "↓ \(Fmt.speed(metrics.netIn))"
        case .battery: metrics.battery.map { "\($0.percent)%\($0.charging ? " ⚡︎" : "")" } ?? String(localized: "сеть")
        }
    }
}

/// Быстрые тумблеры кружками, по четыре в ряд; включённый — белый круг.
struct ToggleGrid: View {
    let toggles: QuickToggles
    /// «Пульт»: «Не спать» встаёт первым кружком, даже если его нет среди выбранных тумблеров.
    var awake: KeepAwake? = nil

    var body: some View {
        var kinds = QuickToggles.shown
        if awake != nil, !kinds.contains(.keepAwake) { kinds.insert(.keepAwake, at: 0) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 10) {
            ForEach(kinds) { k in
                let on = k == .keepAwake && awake != nil ? awake?.active ?? false : toggles.state[k] ?? false
                Button { toggles.toggle(k) } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            Circle().fill(on ? Palette.accent : Palette.fillStrong).frame(width: 36, height: 36)
                            if toggles.busy == k {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: k.symbol).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(on ? Palette.onAccent : Palette.textPrimary)
                            }
                        }
                        Text(k.title).font(Typo.caption).foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .help(k == .keepAwake && awake != nil ? String(localized: "\(k.longTitle) · режимы — правым щелчком") : k.longTitle)
                .accessibilityLabel(k.longTitle)
                .accessibilityValue(on ? String(localized: "Включено") : String(localized: "Выключено"))
                .contextMenu { if k == .keepAwake, let awake { KeepAwakeModes(awake: awake) } }
                .animation(Springs.control, value: on)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.fill))
    }
}

/// Значок строки без плитки: вторичный цвет, ширина как у кружков тумблеров.
struct RowGlyph: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }
    var body: some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .regular)).foregroundStyle(Palette.textSecondary)
            .frame(width: 24).accessibilityHidden(true)
    }
}

/// Отклик на нажатие: лёгкое сжатие до 0,96, отпускание быстрое.
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.1 : 0.16), value: configuration.isPressed)
    }
}

/// «Порты»: сколько занято; щелчок — список с поиском и «Завершить».
struct PortsRow: View {
    let ports: Ports
    @State private var open = false
    @State private var hover = false

    var body: some View {
        Button { open.toggle(); if open { ports.refresh() } } label: {
            HStack(spacing: 10) {
                RowGlyph("network")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Занятые порты").font(Typo.body)
                    if !ports.list.isEmpty {
                        Text(String(localized: "\(ports.list.count) портов", comment: "plural"))
                            .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(hover || open ? Palette.fillStrong : Palette.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .popover(isPresented: $open, arrowEdge: .trailing) { PortsList(ports: ports).frame(width: 340, height: 380) }
    }
}

struct PortsList: View {
    @Bindable var ports: Ports

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                TextField("Порт или приложение", text: $ports.query).textFieldStyle(.plain).font(Typo.body)
                Button { ports.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain)
                    .foregroundStyle(Palette.textSecondary)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill))
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(ports.shown) { p in PortRow(ports: ports, item: p) }
                }
            }
            .overlay {
                if ports.loading && ports.list.isEmpty { ProgressView().controlSize(.small) }
                else if ports.shown.isEmpty { Text(ports.list.isEmpty ? String(localized: "Никто не слушает") : String(localized: "Не найдено")).font(Typo.caption).foregroundStyle(Palette.textSecondary) }
            }
            Text("Показаны только твои процессы").font(.system(size: 10)).foregroundStyle(Palette.textSecondary)
        }
        .padding(Spacing.m)
    }
}

private struct PortRow: View {
    let ports: Ports
    let item: ListeningPort

    var body: some View {
        let app = ports.app(for: item)
        HStack(spacing: 8) {
            Group {
                if let icon = app?.icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "terminal").foregroundStyle(Palette.textSecondary) }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(":\(item.port)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    Text(ports.name(for: item)).font(Typo.body).lineLimit(1)
                }
                Text("\(item.local ? String(localized: "только этот Mac") : item.address) · PID \(item.pid)").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 4)
            if ports.stubborn.contains(item.pid) {
                Button("Принудительно") { ports.terminate(item, force: true) }.buttonStyle(.danger)
            } else {
                Button("Завершить") { ports.terminate(item) }.buttonStyle(.secondary)
            }
        }
        .padding(.horizontal, 6).frame(height: 44)
        .contextMenu {
            Button("Открыть в браузере") { if let u = URL(string: "http://localhost:\(item.port)") { NSWorkspace.shared.open(u) } }
            Button("Скопировать localhost:\(item.port)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("localhost:\(item.port)", forType: .string)
            }
        }
    }
}
