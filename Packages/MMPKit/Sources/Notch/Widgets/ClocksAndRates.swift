import AppKit
import Core
import SwiftUI

// MARK: Часы мира

enum WorldClocks {
    static let key = "module.notch.clocks"

    static var zones: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? ["Europe/London", "America/New_York", "Asia/Tokyo"] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Города для выбора: название по-русски и часовой пояс.
    static let cities: [(String, String)] = [
        (String(localized: "Москва"), "Europe/Moscow"), (String(localized: "Ташкент"), "Asia/Tashkent"), (String(localized: "Алматы"), "Asia/Almaty"), (String(localized: "Бишкек"), "Asia/Bishkek"),
        (String(localized: "Душанбе"), "Asia/Dushanbe"), (String(localized: "Баку"), "Asia/Baku"), (String(localized: "Тбилиси"), "Asia/Tbilisi"), (String(localized: "Ереван"), "Asia/Yerevan"),
        (String(localized: "Киев"), "Europe/Kyiv"), (String(localized: "Минск"), "Europe/Minsk"), (String(localized: "Новосибирск"), "Asia/Novosibirsk"), (String(localized: "Владивосток"), "Asia/Vladivostok"),
        (String(localized: "Стамбул"), "Europe/Istanbul"), (String(localized: "Лондон"), "Europe/London"), (String(localized: "Париж"), "Europe/Paris"), (String(localized: "Берлин"), "Europe/Berlin"),
        (String(localized: "Рим"), "Europe/Rome"), (String(localized: "Мадрид"), "Europe/Madrid"), (String(localized: "Амстердам"), "Europe/Amsterdam"), (String(localized: "Варшава"), "Europe/Warsaw"),
        (String(localized: "Прага"), "Europe/Prague"), (String(localized: "Дубай"), "Asia/Dubai"), (String(localized: "Каир"), "Africa/Cairo"), (String(localized: "Йоханнесбург"), "Africa/Johannesburg"),
        (String(localized: "Дели"), "Asia/Kolkata"), (String(localized: "Бангкок"), "Asia/Bangkok"), (String(localized: "Сингапур"), "Asia/Singapore"), (String(localized: "Гонконг"), "Asia/Hong_Kong"),
        (String(localized: "Пекин"), "Asia/Shanghai"), (String(localized: "Сеул"), "Asia/Seoul"), (String(localized: "Токио"), "Asia/Tokyo"), (String(localized: "Сидней"), "Australia/Sydney"),
        (String(localized: "Нью-Йорк"), "America/New_York"), (String(localized: "Торонто"), "America/Toronto"), (String(localized: "Чикаго"), "America/Chicago"),
        (String(localized: "Мехико"), "America/Mexico_City"), (String(localized: "Лос-Анджелес"), "America/Los_Angeles"), (String(localized: "Сан-Паулу"), "America/Sao_Paulo"),
        (String(localized: "Гонолулу"), "Pacific/Honolulu"),
    ]

    static func name(_ tz: String) -> String {
        cities.first { $0.1 == tz }?.0 ?? tz.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? tz
    }

    /// Разница с часами этого Mac: «+3 ч», «−8 ч», «+5:30».
    static func offset(_ tz: TimeZone, at d: Date) -> String {
        let s = tz.secondsFromGMT(for: d) - TimeZone.current.secondsFromGMT(for: d)
        if s == 0 { return String(localized: "как здесь") }
        let h = abs(s) / 3600, m = (abs(s) % 3600) / 60
        return (s > 0 ? "+" : "−") + (m == 0 ? String(localized: "\(h) ч") : "\(h):\(String(format: "%02d", m))")
    }
}

/// Часы мира: стрелочные, секундная идёт плавно; днём циферблат светлый, ночью тёмный.
struct ClocksWidget: View {
    let size: CGSize

    var body: some View {
        let zones = WorldClocks.zones.compactMap { TimeZone(identifier: $0) }
        let count = size.isWide ? (size.width > 200 ? 3 : 2) : 1
        // Подписи живут поминутно; часто перерисовывается только сам циферблат.
        TimelineView(.everyMinute) { ctx in
            HStack(spacing: 10) {
                if zones.isEmpty {
                    Text("Добавь города в настройках").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                }
                ForEach(Array(zones.prefix(count).enumerated()), id: \.offset) { _, tz in
                    VStack(spacing: 4) {
                        // Кончик секундной идёт ~2 pt/с — 10 кадров достаточно для плавного хода.
                        TimelineView(.animation(minimumInterval: 1 / 10)) { tick in
                            AnalogClock(date: tick.date, timeZone: tz)
                        }
                        .frame(width: count == 1 ? 60 : 54, height: count == 1 ? 60 : 54)
                        Text(WorldClocks.name(tz.identifier)).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        Text(WorldClocks.offset(tz, at: ctx.date)).font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct AnalogClock: View {
    let date: Date
    let timeZone: TimeZone

    /// Календари по поясам — не создавать новый на каждый кадр.
    private static var calendars: [String: Calendar] = [:]

    private static func calendar(_ tz: TimeZone) -> Calendar {
        if let c = calendars[tz.identifier] { return c }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        calendars[tz.identifier] = c
        return c
    }

    var body: some View {
        let c = Self.calendar(timeZone).dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        Canvas { g, s in
            let sec = Double(c.second ?? 0) + Double(c.nanosecond ?? 0) / 1e9
            let min = Double(c.minute ?? 0) + sec / 60
            let hour = Double((c.hour ?? 0) % 12) + min / 60
            let day = (6..<18).contains(c.hour ?? 12)
            let r = Swift.min(s.width, s.height) / 2
            let o = CGPoint(x: s.width / 2, y: s.height / 2)
            let face: Color = day ? Color(hex: 0xF5F5F7) : Color(hex: 0x1C1C1E)
            let ink: Color = day ? .black : .white
            g.fill(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r)), with: .color(face))
            for i in 0..<12 {
                let a = Double(i) / 12 * 2 * .pi
                let long = i % 3 == 0
                var p = Path()
                p.move(to: CGPoint(x: o.x + sin(a) * r * (long ? 0.74 : 0.8), y: o.y - cos(a) * r * (long ? 0.74 : 0.8)))
                p.addLine(to: CGPoint(x: o.x + sin(a) * r * 0.88, y: o.y - cos(a) * r * 0.88))
                g.stroke(p, with: .color(ink.opacity(long ? 0.85 : 0.35)), style: StrokeStyle(lineWidth: long ? 1.6 : 1, lineCap: .round))
            }
            func hand(_ turn: Double, _ len: Double, _ width: Double, _ color: Color, tail: Double = 0) {
                let a = turn * 2 * .pi
                var p = Path()
                p.move(to: CGPoint(x: o.x - sin(a) * r * tail, y: o.y + cos(a) * r * tail))
                p.addLine(to: CGPoint(x: o.x + sin(a) * r * len, y: o.y - cos(a) * r * len))
                g.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            hand(hour / 12, 0.5, 2.6, ink)
            hand(min / 60, 0.74, 1.9, ink)
            hand(sec / 60, 0.8, 1, Color(hex: 0xFB923C), tail: 0.18)
            g.fill(Path(ellipseIn: CGRect(x: o.x - 2.2, y: o.y - 2.2, width: 4.4, height: 4.4)), with: .color(Color(hex: 0xFB923C)))
        }
    }
}

// MARK: Курсы валют

/// Курсы: открытый бесплатный набор курсов (обновляется раз в день), без ключа. Сколько стоит 1 единица в своей валюте.
@Observable final class RatesService {
    nonisolated deinit {}
    static let baseKey = "module.notch.rates.base"
    static let listKey = "module.notch.rates.list"

    /// Своя валюта — в ней показываем цену.
    static var base: String {
        let s = UserDefaults.standard.string(forKey: baseKey)?.uppercased() ?? ""
        return s.count == 3 ? s : (Locale.current.currency?.identifier ?? "USD")
    }

    static var list: [String] {
        let saved = (UserDefaults.standard.string(forKey: listKey) ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).map { $0.uppercased() }.filter { $0.count >= 3 }
        if !saved.isEmpty { return saved }
        return base == "USD" ? ["EUR", "GBP", "JPY"] : ["USD", "EUR", "CNY"].filter { $0 != base }
    }

    /// Цена 1 единицы в своей валюте: сегодня и вчера. Цифры другой базы (сменили свою валюту) не отдаём.
    var today: [String: Double] { ratesBase == Self.base ? todayRates : [:] }
    var yesterday: [String: Double] { ratesBase == Self.base ? yesterdayRates : [:] }
    private var todayRates: [String: Double] = [:]
    private var yesterdayRates: [String: Double] = [:]
    /// Своя валюта, от которой загружены цифры.
    private var ratesBase = ""
    private(set) var loading = false
    private(set) var failed = false
    @ObservationIgnored private var fetched: Date?
    @ObservationIgnored private var fetchedFor = ""
    @ObservationIgnored private var loadingFor = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    func refreshIfStale(force: Bool = false) {
        let key = Self.base + ":" + Self.list.joined(separator: ",")
        // Летящий запрос за те же валюты — ждём его; за другие — отменяем.
        if loading, key == loadingFor { return }
        if !force, !loading, key == fetchedFor, let f = fetched, Date().timeIntervalSince(f) < 3 * 3600 { return }
        task?.cancel()
        loading = true
        loadingFor = key
        let base = Self.base
        if ratesBase != base { todayRates = [:]; yesterdayRates = [:]; ratesBase = base }
        task = Task {
            if let (date, now) = await Self.load(base.lowercased(), tag: "latest") {
                guard !Task.isCancelled else { return }
                todayRates = now
                var prev: [String: Double] = [:]
                if let d = Self.day(date, -1), let (_, p) = await Self.load(base.lowercased(), tag: d) { prev = p }
                guard !Task.isCancelled else { return }
                // «Вчера» не загрузилось — без процентов, а не со старыми цифрами.
                yesterdayRates = prev
                fetched = Date()
                fetchedFor = key
                failed = false
            } else {
                guard !Task.isCancelled else { return }
                failed = today.isEmpty
            }
            loading = false
        }
    }

    private nonisolated static func day(_ s: String, _ delta: Int) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s), let p = Calendar(identifier: .gregorian).date(byAdding: .day, value: delta, to: d) else { return nil }
        return f.string(from: p)
    }

    /// Курсы от своей валюты; возвращает дату набора и цену 1 единицы каждой валюты в своей.
    private nonisolated static func load(_ base: String, tag: String) async -> (String, [String: Double])? {
        let urls = ["https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@\(tag)/v1/currencies/\(base).min.json",
                    "https://\(tag).currency-api.pages.dev/v1/currencies/\(base).min.json"]
        for s in urls {
            guard let url = URL(string: s), let (d, r) = try? await URLSession.shared.data(from: url),
                  (r as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let rates = o[base] as? [String: Any] else { continue }
            var out: [String: Double] = [:]
            for (k, v) in rates { if let n = (v as? NSNumber)?.doubleValue, n > 0 { out[k.uppercased()] = 1 / n } }
            return (o["date"] as? String ?? "", out)
        }
        return nil
    }

    private static let isoCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    static func format(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = AppLocale.current
        f.numberStyle = .decimal
        f.maximumFractionDigits = v >= 100 ? 0 : (v >= 1 ? 2 : 4)
        f.minimumFractionDigits = v >= 100 ? 0 : 2
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    /// Процент с двумя знаками в формате языка интерфейса: «1,25%» / «1.25%».
    static func percent(_ p: Double) -> String {
        p.formatted(.number.precision(.fractionLength(2)).locale(AppLocale.current)) + "%"
    }

    /// Флаг страны валюты (у евро — флаг ЕС); у криптовалют флага нет.
    static func flag(_ code: String) -> String {
        if code == "EUR" { return "🇪🇺" }
        // Только настоящие валюты ISO 4217: BTC — не Бутан, ETH — не Эфиопия.
        guard isoCodes.contains(code) else { return "" }
        let cc = String(code.prefix(2))
        guard Locale.Region.isoRegions.contains(where: { $0.identifier == cc }) else { return "" }
        return cc.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map(String.init).joined()
    }
}

/// Курсы: цифры перекатываются, стрелка — рост или падение за день.
struct RatesWidget: View {
    let service: RatesService
    let size: CGSize

    var body: some View {
        let base = RatesService.base
        let codes = Array(RatesService.list.prefix(size.isWide ? 3 : 1))
        ZStack {
            if service.today.isEmpty {
                if service.failed {
                    VStack(spacing: 6) {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 18)).foregroundStyle(Palette.textSecondary)
                        Text("Нет курсов").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            } else if size.isWide {
                VStack(spacing: 7) {
                    ForEach(codes, id: \.self) { code in row(code, base: base) }
                }
                .padding(.horizontal, 12)
            } else if let code = codes.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(RatesService.flag(code)) 1 \(code)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 0)
                    let v = service.today[code] ?? 0
                    Text(RatesService.format(v)).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textPrimary)
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .contentTransition(.numericText(value: v))
                    Text(base).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.textSecondary)
                    change(code)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: service.today)
        .onAppear { service.refreshIfStale() }
    }

    private func row(_ code: String, base: String) -> some View {
        let v = service.today[code] ?? 0
        return HStack(spacing: 6) {
            Text(RatesService.flag(code)).font(.system(size: 13))
            Text(code).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 4)
            Text(RatesService.format(v) + " " + base).font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText(value: v))
            change(code).frame(width: 52, alignment: .trailing)
        }
    }

    @ViewBuilder private func change(_ code: String) -> some View {
        if let now = service.today[code], let prev = service.yesterday[code], prev > 0 {
            let pct = (now - prev) / prev * 100
            let up = pct >= 0
            HStack(spacing: 2) {
                Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").font(.system(size: 7))
                Text(RatesService.percent(abs(pct)))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(abs(pct) < 0.005 ? Palette.textSecondary : (up ? Palette.success : Palette.danger))
        }
    }
}

// MARK: Настройки

/// Города часов мира: список с удалением и добавление из меню.
struct ClocksSettings: View {
    @State private var zones = WorldClocks.zones

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(zones, id: \.self) { z in
                HStack {
                    Text(WorldClocks.name(z)).font(Typo.body).foregroundStyle(Palette.textPrimary)
                    if let tz = TimeZone(identifier: z) {
                        Text(WorldClocks.offset(tz, at: Date())).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Button { zones.removeAll { $0 == z }; WorldClocks.zones = zones } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(Palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            Menu("Добавить город") {
                ForEach(WorldClocks.cities.filter { !zones.contains($0.1) }, id: \.1) { name, tz in
                    Button(name) { zones.append(tz); WorldClocks.zones = zones }
                }
            }
            .menuStyle(.button).fixedSize()
        }
    }
}
