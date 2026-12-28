import AppKit
import Core
import IOKit.ps
import SwiftUI

/// Свои виджеты Дока. Регистрируются в `DockExtras`, пока модуль работает.
enum DockBuiltins {
    static let ids = ["dock.clock", "dock.battery", "dock.calculator", "dock.generator", "dock.stopwatch", "dock.color"]

    static let calculator = Calculator()
    static let generator = Generator()
    static let stopwatch = Stopwatch()
    static let picker = ColorPick()

    static func register() {
        let x = DockExtras.shared
        let accent = ModuleColor.dock.color

        x.add(.init(id: "dock.clock", title: String(localized: "Часы"), symbol: "clock.fill", tint: accent, group: .time,
                    cardSize: CGSize(width: 260, height: 232),
                    face: {
                        let now = Date()
                        return .init(symbol: "clock.fill", tint: accent,
                                     value: now.formatted(date: .omitted, time: .shortened),
                                     label: now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    },
                    card: { AnyView(ClockCard()) }))

        if Power.read() != nil {
            x.add(.init(id: "dock.battery", title: String(localized: "Батарея"), symbol: "battery.100percent", tint: .green, group: .mac,
                        cardSize: CGSize(width: 260, height: 120),
                        face: {
                            guard let p = Power.read() else { return .init(symbol: "battery.0percent", tint: .secondary, value: "—", label: String(localized: "Батарея")) }
                            return .init(symbol: p.symbol, tint: p.tint, value: "\(p.percent)%", label: p.state,
                                         progress: Double(p.percent) / 100, active: p.charging)
                        },
                        card: { AnyView(BatteryCard()) }))
        }

        x.add(.init(id: "dock.calculator", title: String(localized: "Калькулятор"), symbol: "plus.forwardslash.minus", tint: .orange, group: .tools,
                    cardSize: CGSize(width: 248, height: 282),
                    face: {
                        let c = calculator
                        return .init(symbol: "plus.forwardslash.minus", tint: .orange,
                                     value: c.display == "0" ? String(localized: "Калькулятор") : c.display,
                                     label: String(localized: "Удерживайте"))
                    },
                    card: { AnyView(CalculatorCard(calc: calculator)) }))

        x.add(.init(id: "dock.generator", title: String(localized: "Генератор"), symbol: "key.fill", tint: .yellow, group: .tools,
                    cardSize: CGSize(width: 320, height: 250),
                    tap: {
                        generator.regenerate()
                        generator.copy()
                    },
                    face: {
                        .init(symbol: "key.fill", tint: .yellow, value: generator.faceTitle,
                              label: String(localized: "Щелчок — скопировать"))
                    },
                    card: { AnyView(GeneratorCard(gen: generator)) }))

        x.add(.init(id: "dock.stopwatch", title: String(localized: "Секундомер"), symbol: "stopwatch.fill", tint: .cyan, group: .focus,
                    cardSize: CGSize(width: 250, height: 230),
                    tap: { stopwatch.toggle() },
                    face: {
                        let s = stopwatch
                        return .init(symbol: s.running ? "pause.fill" : "stopwatch.fill", tint: .cyan,
                                     value: Stopwatch.format(s.elapsed(), tenths: false),
                                     label: String(localized: "Секундомер"), active: s.running)
                    },
                    card: { AnyView(StopwatchCard(sw: stopwatch)) }))

        x.add(.init(id: "dock.color", title: String(localized: "Пипетка"), symbol: "eyedropper.halffull", tint: .pink, group: .tools,
                    cardSize: CGSize(width: 260, height: 170),
                    tap: { picker.pick() },
                    face: {
                        let last = picker.recent.first
                        return .init(symbol: "eyedropper.halffull", tint: last.map { Color(nsColor: $0) } ?? .pink,
                                     value: last.map(ColorPick.hex) ?? String(localized: "Пипетка"),
                                     label: String(localized: "Взять цвет"))
                    },
                    card: { AnyView(ColorCard(picker: picker)) }))
    }

    static func unregister() {
        for id in ids { DockExtras.shared.remove(id) }
        stopwatch.pauseIfRunning()
    }
}

// MARK: Копирование

@MainActor func copyToPasteboard(_ s: String, toast: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
    Toasts.shared.show(toast, symbol: "doc.on.doc.fill", tint: Palette.success)
}

// MARK: Часы

private struct ClockCard: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 10) {
                Text(ctx.date.formatted(.dateTime.hour().minute().second()))
                    .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(ctx.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                MonthGrid(date: ctx.date)
            }
        }
    }
}

private struct MonthGrid: View {
    let date: Date

    var body: some View {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
        let days = cal.range(of: .day, in: .month, for: date)?.count ?? 30
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let today = cal.component(.day, from: date)
        let symbols = Array(cal.veryShortStandaloneWeekdaySymbols[(cal.firstWeekday - 1)...] + cal.veryShortStandaloneWeekdaySymbols[..<(cal.firstWeekday - 1)])
        let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        LazyVGrid(columns: cols, spacing: 3) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[i]).font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
            ForEach(100..<(100 + lead + days), id: \.self) { n in
                let i = n - 100
                let d = i - lead + 1
                Text(d > 0 ? "\(d)" : "")
                    .font(.system(size: 11, weight: d == today ? .bold : .regular)).monospacedDigit()
                    .frame(width: 24, height: 20)
                    .background(Circle().fill(d == today ? ModuleColor.dock.color : .clear).frame(width: 22, height: 22))
                    .foregroundStyle(d == today ? Color.black : Color.primary)
            }
        }
    }
}

// MARK: Батарея

struct Power {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var charged: Bool
    var minutes: Int?

    nonisolated(unsafe) private static var cache: (Date, Power?)?

    /// Источник питания из IOKit; nil — батареи нет. Кешируется на 15 с.
    static func read() -> Power? {
        if let c = cache, Date().timeIntervalSince(c.0) < 15 { return c.1 }
        let v = readNow()
        cache = (Date(), v)
        return v
    }

    private static func readNow() -> Power? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let ac = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charged = d["Is Charged"] as? Bool ?? false
            let mins = charging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
            return Power(percent: max > 0 ? cur * 100 / max : cur, charging: charging, onAC: ac, charged: charged,
                         minutes: mins.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    var state: String {
        if charging { return String(localized: "Заряжается") }
        if onAC { return charged || percent >= 99 ? String(localized: "Заряжен") : String(localized: "От сети") }
        return String(localized: "От батареи")
    }

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var tint: Color { percent <= 15 && !onAC ? .red : (percent <= 30 && !onAC ? .orange : .green) }
}

private struct BatteryCard: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            if let p = Power.read() {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(p.percent)%").font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text(p.state).foregroundStyle(.secondary)
                    }
                    Meter(Double(p.percent) / 100, tint: p.tint)
                    if let m = p.minutes {
                        Text(p.charging ? String(localized: "До полного заряда \(m / 60) ч \(m % 60) мин")
                                        : String(localized: "Хватит на \(m / 60) ч \(m % 60) мин"))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: Калькулятор

@Observable final class Calculator {
    nonisolated deinit {}
    private(set) var display = "0"
    private var acc: Double?
    private var op: Character?
    private var typing = false
    private(set) var expression = ""

    var clearTitle: String { typing && display != "0" ? "C" : "AC" }

    func digit(_ d: String) {
        if !typing || display == "0" { display = d == "." ? "0." : d; typing = true; return }
        if d == ".", display.contains(".") { return }
        guard display.filter(\.isNumber).count < 15 else { return }
        display += d
    }

    func operation(_ o: Character) {
        if typing || acc == nil { compute() }
        acc = value
        op = o
        typing = false
        expression = "\(Self.format(value)) \(o)"
    }

    func equals() {
        guard op != nil else { return }
        let rhs = value
        compute()
        expression = ""
        op = nil
        _ = rhs
    }

    func clear() {
        if clearTitle == "C" { display = "0"; typing = false; return }
        display = "0"; acc = nil; op = nil; typing = false; expression = ""
    }

    func sign() { if value != 0 { display = Self.format(-value) } }
    func percent() { display = Self.format(value / 100); typing = false }
    func backspace() {
        guard typing else { return }
        display.removeLast()
        if display.isEmpty || display == "-" { display = "0" }
    }

    private var value: Double { Double(display.replacingOccurrences(of: ",", with: ".")) ?? 0 }

    private func compute() {
        guard let a = acc, let o = op else { return }
        let b = value
        let r: Double
        switch o {
        case "+": r = a + b
        case "−": r = a - b
        case "×": r = a * b
        case "÷": r = b == 0 ? .nan : a / b
        default: r = b
        }
        display = r.isNaN || r.isInfinite ? String(localized: "Ошибка") : Self.format(r)
        acc = r
        typing = false
    }

    static func format(_ v: Double) -> String {
        if v.isNaN { return "0" }
        if abs(v) >= 1e15 || (abs(v) < 1e-9 && v != 0) { return String(format: "%.6g", v) }
        let f = NumberFormatter()
        f.maximumFractionDigits = 10
        f.minimumFractionDigits = 0
        f.decimalSeparator = "."
        f.usesGroupingSeparator = false
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    /// Клавиши: цифры, точка или запятая, + - * / = Enter, Esc, Backspace, %.
    func key(_ s: String) -> Bool {
        switch s {
        case "0"..."9": digit(s)
        case ".", ",": digit(".")
        case "+": operation("+")
        case "-": operation("−")
        case "*", "x", "х": operation("×")
        case "/", ":": operation("÷")
        case "=", "\r": equals()
        case "%": percent()
        case "c", "C", "с", "С": clear()
        default: return false
        }
        return true
    }
}

private struct CalculatorCard: View {
    let calc: Calculator
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(calc.expression).font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 14)
                Text(calc.display)
                    .font(.system(size: 34, weight: .light, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.4)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            let rows: [[String]] = [[calc.clearTitle, "±", "%", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"], ["1", "2", "3", "+"], ["0", ".", "="]]
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { k in
                        Button { press(k) } label: {
                            Text(k).font(.system(size: 19, weight: .medium))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(CalcKey(kind: kind(k)))
                        .frame(width: k == "0" ? 112 : 52)
                    }
                }
                .frame(height: 40)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            if press.key == .delete { calc.backspace(); return .handled }
            if press.key == .return { calc.equals(); return .handled }
            return calc.key(press.characters) ? .handled : .ignored
        }
    }

    private func kind(_ k: String) -> CalcKey.Kind {
        if "÷×−+=".contains(k) { return .op }
        if ["AC", "C", "±", "%"].contains(k) { return .fn }
        return .digit
    }

    private func press(_ k: String) {
        switch k {
        case "AC", "C": calc.clear()
        case "±": calc.sign()
        case "%": calc.percent()
        case "÷", "×", "−", "+": calc.operation(Character(k))
        case "=": calc.equals()
        default: calc.digit(k)
        }
    }
}

private struct CalcKey: ButtonStyle {
    enum Kind { case digit, fn, op }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(kind == .op ? Color.white : Color.primary)
            .background(Capsule().fill(fill.opacity(configuration.isPressed ? 0.6 : 1)))
            .contentShape(Capsule())
    }

    private var fill: Color {
        switch kind {
        case .digit: Color.white.opacity(0.12)
        case .fn: Color.white.opacity(0.24)
        case .op: Color.orange
        }
    }
}

// MARK: Генератор

@Observable final class Generator {
    nonisolated deinit {}
    enum Mode: String, CaseIterable { case password, uuid, number }

    var mode: Mode { didSet { save(); regenerate() } }
    var memorable: Bool { didSet { save(); regenerate() } }
    var length: Double { didSet { save(); regenerate() } }
    var words: Double { didSet { save(); regenerate() } }
    var upper: Bool { didSet { save(); regenerate() } }
    var lower: Bool { didSet { save(); regenerate() } }
    var digits: Bool { didSet { save(); regenerate() } }
    var symbols: Bool { didSet { save(); regenerate() } }
    var numMin: Int { didSet { save() } }
    var numMax: Int { didSet { save() } }
    private(set) var value = ""

    private static let key = "module.dock.generator"

    init() {
        let d = UserDefaults.standard.dictionary(forKey: Self.key) ?? [:]
        mode = Mode(rawValue: d["mode"] as? String ?? "") ?? .password
        memorable = d["memorable"] as? Bool ?? false
        length = d["length"] as? Double ?? 20
        words = d["words"] as? Double ?? 5
        upper = d["upper"] as? Bool ?? true
        lower = d["lower"] as? Bool ?? true
        digits = d["digits"] as? Bool ?? true
        symbols = d["symbols"] as? Bool ?? true
        numMin = d["min"] as? Int ?? 1
        numMax = d["max"] as? Int ?? 100
        regenerate()
    }

    private func save() {
        UserDefaults.standard.set(["mode": mode.rawValue, "memorable": memorable, "length": length, "words": words,
                                   "upper": upper, "lower": lower, "digits": digits, "symbols": symbols,
                                   "min": numMin, "max": numMax], forKey: Self.key)
    }

    var faceTitle: String {
        switch mode {
        case .password: String(localized: "Новый пароль")
        case .uuid: "UUID"
        case .number: String(localized: "Число \(numMin)–\(numMax)")
        }
    }

    func regenerate() {
        switch mode {
        case .uuid: value = UUID().uuidString.lowercased()
        case .number:
            let lo = min(numMin, numMax), hi = max(numMin, numMax)
            value = String(Int.random(in: lo...hi))
        case .password: value = memorable ? memorablePassword() : randomPassword()
        }
    }

    func copy() {
        let what = switch mode {
        case .password: String(localized: "Пароль скопирован")
        case .uuid: String(localized: "UUID скопирован")
        case .number: String(localized: "Число скопировано")
        }
        copyToPasteboard(value, toast: what)
    }

    private var pool: [Character] {
        var s = ""
        if upper { s += "ABCDEFGHJKLMNPQRSTUVWXYZ" }
        if lower { s += "abcdefghijkmnopqrstuvwxyz" }
        if digits { s += "23456789" }
        if symbols { s += "!#$%&*+-=?@^_" }
        return Array(s.isEmpty ? "abcdefghijkmnopqrstuvwxyz" : s)
    }

    private func randomPassword() -> String {
        let p = pool
        var g = SystemRandomNumberGenerator()
        return String((0..<Int(length)).map { _ in p.randomElement(using: &g)! })
    }

    private func memorablePassword() -> String {
        var g = SystemRandomNumberGenerator()
        let seps = symbols ? Array("-_.!#") : ["-"]
        var parts: [String] = []
        for _ in 0..<Int(words) {
            var w = Self.wordList.randomElement(using: &g)!
            if upper { w = w.prefix(1).uppercased() + w.dropFirst() }
            parts.append(w)
        }
        var out = ""
        for (i, w) in parts.enumerated() {
            out += w
            if i < parts.count - 1 {
                out += digits && i == 0 ? String(Int.random(in: 10...99)) : String(seps.randomElement(using: &g)!)
            }
        }
        return out
    }

    /// Стойкость в битах: размер набора в степени длины.
    var bits: Double {
        switch mode {
        case .uuid: 122
        case .number: log2(Double(abs(numMax - numMin) + 1))
        case .password:
            memorable ? words * log2(Double(Self.wordList.count)) + (digits ? 6.5 : 0)
                      : length * log2(Double(pool.count))
        }
    }

    var strength: (String, Color, Double) {
        switch bits {
        case ..<40: (String(localized: "Слабый"), .red, 0.25)
        case ..<64: (String(localized: "Средний"), .orange, 0.5)
        case ..<90: (String(localized: "Надёжный"), .green, 0.8)
        default: (String(localized: "Очень надёжный"), .green, 1)
        }
    }

    static let wordList = """
    acorn amber anchor apple arrow aspen atlas autumn badge bamboo banjo basil beacon berry birch biscuit blossom bluff \
    bonfire breeze brick bridge brook bubble butter cabin cactus canyon carbon castle cedar cello chalk cherry cider cinder \
    citrus clover cobalt comet copper coral cotton cricket crystal daisy dawn delta denim desert dolphin dragon drift dune \
    eagle echo ember falcon fennel fern fiddle flint forest fossil fox frost galaxy garden garnet ginger glacier granite \
    grape gravel harbor harvest hazel heron hollow honey horizon iris island ivory jasmine jungle juniper kayak kettle \
    kiwi lagoon lantern lava lemon lilac linen lotus lunar maple marble meadow melon mint mirror moss nectar nickel \
    nimbus north nutmeg oasis ocean olive onyx orbit orchid otter oyster panda paper pebble pepper pine pixel planet \
    plum polar poppy prairie prism quartz quill rabbit radar raven reef ripple river robin rocket saffron sage sail \
    salmon sand satin shadow shell sierra silver sketch slate solar sparrow spice spruce squid star stone storm summit \
    sunset swift tango teal thistle thunder tiger timber topaz tulip tundra velvet violet walnut willow winter zephyr
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
}

private struct GeneratorCard: View {
    @Bindable var gen: Generator

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $gen.mode) {
                Text(String(localized: "Пароль")).tag(Generator.Mode.password)
                Text("UUID").tag(Generator.Mode.uuid)
                Text(String(localized: "Число")).tag(Generator.Mode.number)
            }
            .pickerStyle(.segmented).labelsHidden()

            Text(gen.value)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .lineLimit(3).minimumScaleFactor(0.6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))

            HStack {
                if gen.mode == .password {
                    let s = gen.strength
                    Meter(s.2, tint: s.1).frame(width: 60)
                    Text(s.0).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { gen.regenerate() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).help(String(localized: "Другой"))
                Button(String(localized: "Скопировать")) { gen.copy(); DockExtras.shared.closeCard() }
                    .buttonStyle(.primary)
                    .fixedSize()
            }

            switch gen.mode {
            case .password:
                HStack {
                    Picker("", selection: $gen.memorable) {
                        Text(String(localized: "Случайный")).tag(false)
                        Text(String(localized: "Из слов")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    Spacer()
                    Text(gen.memorable ? String(localized: "\(Int(gen.words)) слов") : String(localized: "\(Int(gen.length)) знаков"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                if gen.memorable {
                    Slider(value: Binding(get: { gen.words }, set: { gen.words = $0.rounded() }), in: 3...10)
                } else {
                    Slider(value: Binding(get: { gen.length }, set: { gen.length = $0.rounded() }), in: 8...64)
                }
                HStack(spacing: 6) {
                    chip("A–Z", $gen.upper); chip("a–z", $gen.lower); chip("0–9", $gen.digits); chip("#$&", $gen.symbols)
                }
            case .uuid:
                Text(String(localized: "Случайный UUID версии 4")).font(.system(size: 11)).foregroundStyle(.secondary)
            case .number:
                HStack {
                    Text(String(localized: "От")).foregroundStyle(.secondary)
                    TextField("", value: $gen.numMin, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                    Text(String(localized: "до")).foregroundStyle(.secondary)
                    TextField("", value: $gen.numMax, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                }
                .font(.system(size: 12))
            }
        }
    }

    private func chip(_ t: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(t).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(on.wrappedValue ? ModuleColor.dock.color.opacity(0.85) : Color.white.opacity(0.1)))
                .foregroundStyle(on.wrappedValue ? Color.black : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Секундомер

@Observable final class Stopwatch {
    nonisolated deinit {}
    private(set) var started: Date?
    private(set) var stored: TimeInterval = 0
    private(set) var laps: [TimeInterval] = []

    var running: Bool { started != nil }

    func elapsed(_ now: Date = Date()) -> TimeInterval { stored + (started.map { now.timeIntervalSince($0) } ?? 0) }

    func toggle() {
        if let s = started { stored += Date().timeIntervalSince(s); started = nil } else { started = Date() }
    }

    func pauseIfRunning() { if running { toggle() } }

    func lap() { if running { laps.insert(elapsed(), at: 0) } }

    func reset() { started = nil; stored = 0; laps = [] }

    static func format(_ t: TimeInterval, tenths: Bool) -> String {
        let total = Int(t)
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if tenths { out += String(format: ",%d", Int((t - Double(total)) * 10)) }
        return out
    }
}

private struct StopwatchCard: View {
    let sw: Stopwatch

    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 0.05, paused: !sw.running)) { ctx in
                Text(Stopwatch.format(sw.elapsed(ctx.date), tenths: true))
                    .font(.system(size: 40, weight: .light, design: .rounded)).monospacedDigit()
            }
            HStack(spacing: 10) {
                Button(sw.running ? String(localized: "Круг") : String(localized: "Сброс")) {
                    sw.running ? sw.lap() : sw.reset()
                }
                .buttonStyle(.secondary)
                .disabled(!sw.running && sw.elapsed() == 0)
                Button(sw.running ? String(localized: "Стоп") : String(localized: "Старт")) { sw.toggle() }
                    .buttonStyle(.primary)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(sw.laps.enumerated()), id: \.offset) { i, t in
                        HStack {
                            Text(String(localized: "Круг \(sw.laps.count - i)")).foregroundStyle(.secondary)
                            Spacer()
                            Text(Stopwatch.format(t, tenths: true)).monospacedDigit()
                        }
                        .font(.system(size: 12))
                    }
                }
            }
        }
    }
}

// MARK: Пипетка

@Observable final class ColorPick {
    nonisolated deinit {}
    private(set) var recent: [NSColor] = []
    private static let key = "module.dock.colors"

    init() {
        recent = (UserDefaults.standard.stringArray(forKey: Self.key) ?? []).compactMap(Self.color(hex:))
    }

    /// Лупа macOS: выбранный цвет — в историю и в буфер в виде HEX.
    func pick() {
        DockExtras.shared.closeCard()
        NSColorSampler().show { [weak self] c in
            MainActor.assumeIsolated {
                guard let self, let c = c?.usingColorSpace(.sRGB) else { return }
                self.recent.removeAll { Self.hex($0) == Self.hex(c) }
                self.recent.insert(c, at: 0)
                self.recent = Array(self.recent.prefix(10))
                UserDefaults.standard.set(self.recent.map(Self.hex), forKey: Self.key)
                copyToPasteboard(Self.hex(c), toast: String(localized: "Цвет \(Self.hex(c)) скопирован"))
            }
        }
    }

    static func hex(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return String(format: "#%02X%02X%02X", Int(round(s.redComponent * 255)), Int(round(s.greenComponent * 255)), Int(round(s.blueComponent * 255)))
    }

    static func rgb(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return "rgb(\(Int(round(s.redComponent * 255))), \(Int(round(s.greenComponent * 255))), \(Int(round(s.blueComponent * 255))))"
    }

    static func color(hex: String) -> NSColor? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

private struct ColorCard: View {
    let picker: ColorPick

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let c = picker.recent.first {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: c)).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        copyLine(ColorPick.hex(c))
                        copyLine(ColorPick.rgb(c))
                    }
                }
            } else {
                Text(String(localized: "Щёлкните «Взять цвет» и укажите точку на экране")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(Array(picker.recent.dropFirst().prefix(8).enumerated()), id: \.offset) { _, c in
                    Button { copyToPasteboard(ColorPick.hex(c), toast: String(localized: "Цвет \(ColorPick.hex(c)) скопирован")) } label: {
                        Circle().fill(Color(nsColor: c)).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain).help(ColorPick.hex(c))
                }
            }
            Spacer(minLength: 0)
            Button(String(localized: "Взять цвет")) { picker.pick() }.buttonStyle(.primary)
        }
    }

    private func copyLine(_ s: String) -> some View {
        Button { copyToPasteboard(s, toast: String(localized: "Скопировано: \(s)")) } label: {
            HStack(spacing: 6) {
                Text(s).font(.system(size: 13, weight: .medium, design: .monospaced))
                Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}
