import AppKit
import Core
import SwiftUI
import Synchronization

// MARK: Данные

/// Город для погоды.
nonisolated struct WeatherPlace: Codable, Equatable, Hashable, Sendable {
    var name: String
    var detail: String
    var lat: Double
    var lon: Double
}

nonisolated struct WeatherData: Equatable, Sendable {
    struct Hour: Equatable, Sendable { let time: Date; let temp: Double; let code: Int; let isDay: Bool }
    struct Day: Equatable, Sendable { let date: Date; let code: Int; let min: Double; let max: Double; let sunrise: Date; let sunset: Date }
    var temp: Double
    var feels: Double
    var code: Int
    var isDay: Bool
    var wind: Double
    var hours: [Hour]
    var days: [Day]
    var fetched: Date
    /// Часовой пояс города — часы прогноза по местному времени.
    var timeZone: TimeZone

    /// Сегодняшний день по часам города (первый в прогнозе может быть уже вчерашним).
    func today(_ now: Date) -> Day? {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return days.first { c.isDate($0.date, inSameDayAs: now) } ?? days.first
    }

    /// Ближайший настоящий восход после `now` (в полярную ночь восхода нет).
    func nextSunrise(after now: Date) -> Date? {
        days.first { !$0.polar && $0.sunrise > now }?.sunrise
    }

    /// День или ночь сейчас — по прогнозу на этот час, иначе по текущей погоде.
    func isDay(at now: Date) -> Bool {
        hours.last { $0.time <= now }?.isDay ?? isDay
    }

    /// Время по часам города в формате системы (12/24 часа).
    func clock(_ d: Date) -> String { WidgetTime.short(d, timeZone) }
}

extension WeatherData.Day {
    /// Полярный день или ночь: сервис отдаёт восход и закат равными полуночи.
    nonisolated var polar: Bool { sunset <= sunrise }
}

/// Единицы погоды по региону Mac. Храним °C и м/с, переводим только при показе.
nonisolated enum WeatherUnits {
    /// Фаренгейт: выбран в настройках системы, а если не выбран — по системе мер (США).
    static var fahrenheit: Bool {
        if let u = UserDefaults.standard.string(forKey: "AppleTemperatureUnit") { return u == "Fahrenheit" }
        return Locale.current.measurementSystem == .us
    }

    static func temp(_ c: Double) -> Double { fahrenheit ? c * 9 / 5 + 32 : c }

    /// «21°» в своих единицах.
    static func deg(_ c: Double) -> String { "\(Int(temp(c).rounded()))°" }

    /// Ветер: мили в час в США и Великобритании, иначе метры в секунду.
    static func wind(_ ms: Double) -> String {
        let ms = max(ms, 0)
        let mph = Locale.current.measurementSystem == .us || Locale.current.measurementSystem == .uk
        return mph ? String(localized: "\(Int((ms * 2.236_94).rounded())) миль/ч") : String(localized: "\(Int(ms.rounded())) м/с")
    }
}

/// Время в виджетах: язык приложения, 12/24 часа — как в системе.
nonisolated enum WidgetTime {
    static var locale: Locale {
        var c = Locale.Components(locale: AppLocale.current)
        c.hourCycle = Locale.current.hourCycle
        return Locale(components: c)
    }

    static var twelveHour: Bool { [.oneToTwelve, .zeroToEleven].contains(Locale.current.hourCycle) }

    /// «14:05» или «2:05 PM».
    static func short(_ d: Date, _ tz: TimeZone = .current) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: tz))
    }

    /// Часы и минуты без AM/PM — для крупных цифр: «14:05» или «2:05».
    static func digits(_ d: Date, _ tz: TimeZone = .current) -> String {
        d.formatted(Date.FormatStyle(locale: locale, timeZone: tz).hour(.defaultDigits(amPM: .omitted)).minute())
    }

    /// Убирает AM/PM из строки — для тесных мест: «восход 6:05 AM» → «восход 6:05».
    static func dropAMPM(_ s: String) -> String {
        guard twelveHour else { return s }
        var out = s
        // Только сразу после цифр времени: «AM» в обычном тексте не трогаем.
        for sym in ampmSymbols() { out = strip(sym, from: out) }
        return out
    }

    /// Символы AM/PM по локали — кэш: календарь не собирается на каждый вызов.
    private static let ampmCache = Mutex<(key: String, symbols: [String])?>(nil)

    private static func ampmSymbols() -> [String] {
        let key = Locale.current.identifier
        if let hit = ampmCache.withLock({ $0?.key == key ? $0?.symbols : nil }) { return hit }
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        let symbols = [c.amSymbol, c.pmSymbol].filter { !$0.isEmpty }
        ampmCache.withLock { $0 = (key: key, symbols: symbols) }
        return symbols
    }

    /// Убирает `sym` (и один пробел перед ним) сразу после цифры, если за ним пробел или конец строки.
    private static func strip(_ sym: String, from s: String) -> String {
        func digit(_ ch: Character) -> Bool { ch.unicodeScalars.first?.properties.numericType == .decimal }
        var cuts: [Range<String.Index>] = []
        var from = s.startIndex
        while from < s.endIndex, let r = s.range(of: sym, range: from..<s.endIndex) {
            from = r.upperBound
            guard r.upperBound == s.endIndex || s[r.upperBound].isWhitespace, r.lowerBound > s.startIndex else { continue }
            let prev = s.index(before: r.lowerBound)
            if digit(s[prev]) {
                cuts.append(r)
            } else if s[prev].isWhitespace, prev > s.startIndex, digit(s[s.index(before: prev)]) {
                cuts.append(prev..<r.upperBound)
            }
        }
        guard !cuts.isEmpty else { return s }
        var out = s
        for r in cuts.reversed() { out.removeSubrange(r) }
        return out
    }
}

/// Погода: бесплатный открытый сервис прогноза, без ключа. Город — из настроек, по умолчанию — по часовому поясу Mac.
@Observable final class WeatherService {
    nonisolated deinit {}
    static let placeKey = "module.notch.weather.place"
    private(set) var data: WeatherData?
    private(set) var loading = false
    private(set) var failed = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Запросы с коротким таймаутом: по умолчанию минута, и всё это время виджет крутит загрузку.
    nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c)
    }()

    var place: WeatherPlace? {
        guard let d = UserDefaults.standard.data(forKey: Self.placeKey) else { return nil }
        return try? JSONDecoder().decode(WeatherPlace.self, from: d)
    }

    func setPlace(_ p: WeatherPlace?) {
        if let p, let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: Self.placeKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.placeKey) }
        data = nil
        refreshIfStale(force: true)
    }

    func refreshIfStale(force: Bool = false) {
        // Принудительное (смена города) — не ждёт летящий запрос, а отменяет его.
        guard !loading || force else { return }
        if !force, let d = data, Date().timeIntervalSince(d.fetched) < 20 * 60 { return }
        task?.cancel()
        loading = true
        task = Task {
            var p = place
            if p == nil {
                // Город по часовому поясу: «Asia/Tashkent» → «Tashkent».
                let city = TimeZone.current.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? ""
                p = await Self.search(city).first
                guard !Task.isCancelled else { return }
                if let p, place == nil, let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: Self.placeKey) }
            }
            var d: WeatherData?
            if let p { d = await Self.fetch(p) }
            guard !Task.isCancelled else { return }
            loading = false
            // Пока ждали ответ, город сменили: старую погоду под новым именем не показываем.
            guard p == place else { refreshIfStale(force: true); return }
            if let d {
                data = d
                failed = false
            } else {
                failed = data == nil
            }
        }
    }

    nonisolated static func search(_ query: String) async -> [WeatherPlace] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search") else { return [] }
        c.queryItems = [.init(name: "name", value: q), .init(name: "count", value: "6"), .init(name: "language", value: Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? "en" : "ru")]
        guard let url = c.url, let (d, _) = try? await session.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { r in
            guard let name = r["name"] as? String, let lat = r["latitude"] as? Double, let lon = r["longitude"] as? Double else { return nil }
            let detail = [r["admin1"] as? String, r["country"] as? String].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
            return WeatherPlace(name: name, detail: detail, lat: lat, lon: lon)
        }
    }

    nonisolated static func fetch(_ p: WeatherPlace) async -> WeatherData? {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(p.lat)), .init(name: "longitude", value: String(p.lon)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m"),
            .init(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            .init(name: "timezone", value: "auto"), .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "7"), .init(name: "wind_speed_unit", value: "ms"),
        ]
        guard let url = c.url, let (d, _) = try? await session.data(from: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let cur = o["current"] as? [String: Any], let hourly = o["hourly"] as? [String: Any],
              let daily = o["daily"] as? [String: Any] else { return nil }
        func nums(_ dict: [String: Any], _ k: String) -> [Double] { (dict[k] as? [NSNumber])?.map(\.doubleValue) ?? [] }
        func date(_ v: Double) -> Date { Date(timeIntervalSince1970: v) }
        let ht = nums(hourly, "time"), htemp = nums(hourly, "temperature_2m"), hcode = nums(hourly, "weather_code"), hday = nums(hourly, "is_day")
        let now = Date().addingTimeInterval(-3600)
        var hours: [WeatherData.Hour] = []
        for i in ht.indices where i < htemp.count && i < hcode.count && i < hday.count && date(ht[i]) > now {
            hours.append(.init(time: date(ht[i]), temp: htemp[i], code: Int(hcode[i]), isDay: hday[i] > 0))
            if hours.count >= 24 { break }
        }
        let dt = nums(daily, "time"), dcode = nums(daily, "weather_code"), dmax = nums(daily, "temperature_2m_max"),
            dmin = nums(daily, "temperature_2m_min"), rise = nums(daily, "sunrise"), set = nums(daily, "sunset")
        var days: [WeatherData.Day] = []
        for i in dt.indices where i < dcode.count && i < dmax.count && i < dmin.count && i < rise.count && i < set.count {
            days.append(.init(date: date(dt[i]), code: Int(dcode[i]), min: dmin[i], max: dmax[i], sunrise: date(rise[i]), sunset: date(set[i])))
        }
        let offset = (o["utc_offset_seconds"] as? NSNumber)?.intValue ?? TimeZone.current.secondsFromGMT()
        return WeatherData(temp: (cur["temperature_2m"] as? NSNumber)?.doubleValue ?? 0,
                           feels: (cur["apparent_temperature"] as? NSNumber)?.doubleValue ?? 0,
                           code: (cur["weather_code"] as? NSNumber)?.intValue ?? 0,
                           isDay: ((cur["is_day"] as? NSNumber)?.intValue ?? 1) > 0,
                           wind: (cur["wind_speed_10m"] as? NSNumber)?.doubleValue ?? 0,
                           hours: hours, days: days, fetched: Date(),
                           timeZone: TimeZone(identifier: o["timezone"] as? String ?? "") ?? TimeZone(secondsFromGMT: offset) ?? .current)
    }
}

/// Небо по коду погоды (WMO).
enum Sky {
    case clear, partly, cloudy, fog, drizzle, rain, snow, thunder

    init(code: Int) {
        switch code {
        case 0: self = .clear
        case 1, 2: self = .partly
        case 3: self = .cloudy
        case 45, 48: self = .fog
        case 51...57: self = .drizzle
        case 61...67, 80...82: self = .rain
        case 71...77, 85, 86: self = .snow
        case 95...99: self = .thunder
        default: self = .cloudy
        }
    }

    var title: String {
        switch self {
        case .clear: String(localized: "Ясно")
        case .partly: String(localized: "Переменная облачность")
        case .cloudy: String(localized: "Пасмурно")
        case .fog: String(localized: "Туман")
        case .drizzle: String(localized: "Морось")
        case .rain: String(localized: "Дождь")
        case .snow: String(localized: "Снег")
        case .thunder: String(localized: "Гроза")
        }
    }

    func symbol(day: Bool) -> String {
        switch self {
        case .clear: day ? "sun.max.fill" : "moon.stars.fill"
        case .partly: day ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle: "cloud.drizzle.fill"
        case .rain: "cloud.rain.fill"
        case .snow: "cloud.snow.fill"
        case .thunder: "cloud.bolt.rain.fill"
        }
    }

    func colors(day: Bool) -> [Color] {
        let hex: (UInt32, UInt32) = switch self {
        case .clear: day ? (0x1D4ED8, 0x60A5FA) : (0x070B1F, 0x1E2A4A)
        case .partly: day ? (0x2563EB, 0x93C5FD) : (0x0B1120, 0x283548)
        case .cloudy: day ? (0x475569, 0x94A3B8) : (0x111827, 0x374151)
        case .fog: day ? (0x6B7280, 0xA8B0BD) : (0x1F2937, 0x4B5563)
        case .drizzle, .rain: day ? (0x1E293B, 0x52627A) : (0x0B1220, 0x1E293B)
        case .snow: day ? (0x5B6B82, 0xC7D2E0) : (0x172033, 0x475569)
        case .thunder: (0x120F2E, 0x312E81)
        }
        return [Color(hex: hex.0), Color(hex: hex.1)]
    }
}

/// Псевдослучайное число 0…1 — частицы стоят на своих местах от кадра к кадру.
private func rnd(_ i: Int, _ k: Int) -> Double {
    let x = sin(Double(i * 127 + k * 311) + 0.5) * 43758.5453
    return x - floor(x)
}

/// Живое небо: солнце с лучами, звёзды, облака, дождь, снег, вспышки грозы.
struct SkyView: View {
    let sky: Sky
    let day: Bool

    /// Быстрые или мелкие частицы (дождь, снег, вспышки) — только у этих погод.
    private var fast: Bool { sky == .rain || sky == .drizzle || sky == .thunder || sky == .snow }

    var body: some View {
        ZStack {
            // Медленный слой: звёзды, солнце, облака — им хватает 12 кадров.
            TimelineView(.animation(minimumInterval: 1 / 12)) { ctx in
                slow(ctx.date.timeIntervalSinceReferenceDate)
            }
            // Быстрый слой — дождь, снег и гроза, 30 кадров (мелкие хлопья на 12 дёргаются); при другой погоде его нет.
            if fast {
                TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                    rain(ctx.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .background(LinearGradient(colors: sky.colors(day: day), startPoint: .top, endPoint: .bottom))
    }

    private func slow(_ t: Double) -> some View {
        Canvas { g, s in
            let w = s.width, h = s.height
            // Звёзды — ночью, если небо видно.
            if !day, sky == .clear || sky == .partly {
                for i in 0..<26 {
                    let a = 0.25 + 0.75 * abs(sin(t * (0.6 + rnd(i, 3)) + rnd(i, 4) * 6))
                    let r = 0.6 + rnd(i, 5) * 1.1
                    g.fill(Path(ellipseIn: CGRect(x: rnd(i, 1) * w, y: rnd(i, 2) * h * 0.8, width: r * 2, height: r * 2)),
                           with: .color(.white.opacity(a * 0.9)))
                }
            }
            // Солнце: свечение дышит, лучи медленно вращаются.
            if day, sky == .clear || sky == .partly {
                let c = CGPoint(x: w * 0.82, y: h * 0.16)
                let pulse = 1 + 0.08 * sin(t * 1.4)
                g.drawLayer { l in
                    l.translateBy(x: c.x, y: c.y)
                    l.rotate(by: .radians(t * 0.15))
                    for i in 0..<12 {
                        var p = Path()
                        p.move(to: .zero)
                        p.addArc(center: .zero, radius: w * 0.9, startAngle: .degrees(Double(i) * 30 - 3), endAngle: .degrees(Double(i) * 30 + 3), clockwise: false)
                        p.closeSubpath()
                        l.fill(p, with: .color(.white.opacity(0.06)))
                    }
                }
                let r = 46 * pulse
                g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                       with: .radialGradient(Gradient(colors: [Color(hex: 0xFFF3B0).opacity(0.9), Color(hex: 0xFDE047).opacity(0.25), .clear]),
                                             center: c, startRadius: 4, endRadius: r))
            }
            // Облака плывут.
            if sky != .clear {
                let n = sky == .partly ? 2 : 4
                let alpha = (day ? 0.32 : 0.14) * (sky == .fog ? 1.3 : 1)
                g.drawLayer { l in
                    l.addFilter(.blur(radius: 9))
                    for i in 0..<n {
                        let speed = 6 + rnd(i, 7) * 8
                        let x = (rnd(i, 8) * (w + 120) + t * speed).truncatingRemainder(dividingBy: w + 120) - 60
                        let y = h * (0.12 + rnd(i, 9) * 0.45)
                        let cw = 60 + rnd(i, 10) * 50
                        l.fill(Path(ellipseIn: CGRect(x: x - cw / 2, y: y, width: cw, height: cw * 0.42)), with: .color(.white.opacity(alpha)))
                        l.fill(Path(ellipseIn: CGRect(x: x - cw * 0.15, y: y - cw * 0.16, width: cw * 0.5, height: cw * 0.42)), with: .color(.white.opacity(alpha)))
                    }
                }
            }
        }
    }

    private func rain(_ t: Double) -> some View {
        Canvas { g, s in
            let w = s.width, h = s.height
            // Дождь косыми штрихами.
            if sky == .rain || sky == .drizzle || sky == .thunder {
                let n = sky == .drizzle ? 18 : 36
                for i in 0..<n {
                    let speed = 140 + rnd(i, 11) * 90
                    let y = (rnd(i, 12) * h + t * speed).truncatingRemainder(dividingBy: h + 20) - 10
                    let x = rnd(i, 13) * (w + 20) - y * 0.18
                    let len = 7 + rnd(i, 14) * 6
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x - len * 0.18, y: y + len))
                    g.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 1)
                }
            }
            // Снег кружится.
            if sky == .snow {
                for i in 0..<30 {
                    let speed = 10 + rnd(i, 15) * 14
                    let y = (rnd(i, 16) * h + t * speed).truncatingRemainder(dividingBy: h + 6) - 3
                    let x = rnd(i, 17) * w + sin(t * (0.8 + rnd(i, 18)) + rnd(i, 19) * 6) * 6
                    let r = 1 + rnd(i, 20) * 1.4
                    g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.85)))
                }
            }
            // Гроза: короткие вспышки раз в несколько секунд.
            if sky == .thunder {
                let ph = t.truncatingRemainder(dividingBy: 5.3)
                let a = ph < 0.07 ? 0.45 : (ph > 0.15 && ph < 0.21 ? 0.3 : 0)
                if a > 0 { g.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white.opacity(a))) }
            }
        }
    }
}

private func deg(_ v: Double) -> String { WeatherUnits.deg(v) }

// MARK: Виджет

/// Погода: живое небо фоном, температура крупно; в широком — ближайшие часы.
struct WeatherWidget: View {
    let service: WeatherService
    let size: CGSize

    @Environment(\.widgetBare) private var bare

    var body: some View {
        ZStack {
            if let d = service.data {
                let sky = Sky(code: d.code)
                if !bare { SkyView(sky: sky, day: d.isDay) }
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(service.place?.name ?? "").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                        Text(deg(d.temp)).font(.system(size: 32, weight: .medium, design: .rounded)).foregroundStyle(.white)
                            .contentTransition(.numericText(value: d.temp))
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            Image(systemName: sky.symbol(day: d.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 11))
                            Text(sky.title).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                        }
                        if let today = d.days.first {
                            Text("↑\(deg(today.max)) ↓\(deg(today.min))").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    if size.isWide {
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            ForEach(d.hours.prefix(size.width > 260 ? 4 : 2), id: \.time) { h in hourColumn(h, d.timeZone) }
                        }
                        .padding(.top, 14)
                    }
                }
                .padding(12)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            } else if service.failed {
                VStack(spacing: 6) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 18)).foregroundStyle(Palette.textSecondary)
                    Text("Нет погоды").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear { service.refreshIfStale() }
    }

    private func hourColumn(_ h: WeatherData.Hour, _ tz: TimeZone) -> some View {
        VStack(spacing: 5) {
            Text(Self.hour(h.time, tz)).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            Image(systemName: Sky(code: h.code).symbol(day: h.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 13)).frame(height: 16)
            Text(deg(h.temp)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
        }
    }

    /// Час прогноза по часам города: «08» или, при 12-часовом формате системы, «8 AM».
    static func hour(_ d: Date, _ tz: TimeZone) -> String {
        if WidgetTime.twelveHour {
            return d.formatted(Date.FormatStyle(locale: WidgetTime.locale, timeZone: tz).hour(.defaultDigits(amPM: .abbreviated)))
        }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return String(format: "%02d", c.component(.hour, from: d))
    }
}

/// Погода во весь остров: сейчас, по часам и на неделю.
struct WeatherDetail: View {
    let model: IslandModel

    var body: some View {
        let service = model.hub?.weather
        ZStack {
            if let service, let d = service.data {
                let sky = Sky(code: d.code)
                SkyView(sky: sky, day: d.isDay)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(deg(d.temp)).font(.system(size: 34, weight: .medium, design: .rounded)).foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(service.place?.name ?? "").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            Text("\(sky.title) · ощущается как \(deg(d.feels)) · ветер \(WeatherUnits.wind(d.wind))")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        }
                    }
                    HStack(spacing: 0) {
                        ForEach(d.hours.prefix(10), id: \.time) { h in
                            VStack(spacing: 4) {
                                Text(WeatherWidget.hour(h.time, d.timeZone)).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                                Image(systemName: Sky(code: h.code).symbol(day: h.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 13)).frame(height: 15)
                                Text(deg(h.temp)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    weekRow(d)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, IslandModel.homePad)
        .padding(.top, model.notch.height + 8)
        .padding(.bottom, 12)
        .onAppear { service?.refreshIfStale() }
    }

    /// Неделя: полоса от минимума до максимума на общей шкале.
    private func weekRow(_ d: WeatherData) -> some View {
        let days = Array(d.days.prefix(6))
        let lo = days.map(\.min).min() ?? 0, hi = days.map(\.max).max() ?? 1
        return HStack(spacing: 8) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                VStack(spacing: 3) {
                    Text(i == 0 ? String(localized: "Сег") : day.date.formatted(Date.FormatStyle(locale: AppLocale.current, timeZone: d.timeZone).weekday(.abbreviated)).capitalized)
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    Image(systemName: Sky(code: day.code).symbol(day: true)).symbolRenderingMode(.multicolor).font(.system(size: 12)).frame(height: 14)
                    GeometryReader { geo in
                        let span = max(hi - lo, 1)
                        let x0 = (day.min - lo) / span * geo.size.width, x1 = (day.max - lo) / span * geo.size.width
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.18))
                            Capsule().fill(LinearGradient(colors: [Color(hex: 0x7DD3FC), Color(hex: 0xFCD34D)], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(x1 - x0, 4)).offset(x: x0)
                        }
                    }
                    .frame(height: 4)
                    Text("\(deg(day.min)) \(deg(day.max))").font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: Солнце и луна

/// Днём — дуга солнца от восхода до заката, солнце светится на своём месте; ночью — луна в нужной фазе.
struct SunMoonWidget: View {
    let service: WeatherService
    let size: CGSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let now = ctx.date
            if let d = service.data, let today = d.today(now) {
                if today.polar {
                    // Полярный день или ночь: времени восхода нет, день или ночь — по прогнозу.
                    if d.isDay(at: now) { dayView(today, d, now: now, polar: true) } else { nightView(d.nextSunrise(after: now), d, now: now) }
                } else if now >= today.sunrise && now < today.sunset {
                    dayView(today, d, now: now)
                } else {
                    let next = now < today.sunrise ? today.sunrise : d.nextSunrise(after: now)
                    nightView(next, d, now: now)
                }
            } else if service.failed {
                Text("Нет данных о солнце").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear { service.refreshIfStale() }
    }

    private func dayView(_ day: WeatherData.Day, _ d: WeatherData, now: Date, polar: Bool = false) -> some View {
        // В полярный день солнце не садится — стоит в зените дуги.
        let f = polar ? 0.5 : min(max(now.timeIntervalSince(day.sunrise) / day.sunset.timeIntervalSince(day.sunrise), 0), 1)
        return ZStack {
            LinearGradient(colors: [Color(hex: 0x0C1A3A), Color(hex: 0x3B2A12)], startPoint: .top, endPoint: .bottom)
            Canvas { g, s in
                let left = CGPoint(x: 14, y: s.height * 0.66), right = CGPoint(x: s.width - 14, y: s.height * 0.66)
                let top = s.height * 0.16
                func pt(_ u: Double) -> CGPoint {
                    CGPoint(x: left.x + (right.x - left.x) * u, y: left.y - (left.y - top) * sin(.pi * u))
                }
                var arc = Path(), done = Path()
                arc.move(to: left); done.move(to: left)
                for i in 1...60 {
                    let u = Double(i) / 60
                    arc.addLine(to: pt(u))
                    if u <= f { done.addLine(to: pt(u)) }
                }
                done.addLine(to: pt(f))
                g.stroke(arc, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 4]))
                g.stroke(done, with: .linearGradient(Gradient(colors: [Color(hex: 0xF59E0B), Color(hex: 0xFDE047)]), startPoint: left, endPoint: pt(f)),
                         style: StrokeStyle(lineWidth: 2, lineCap: .round))
                var horizon = Path()
                horizon.move(to: CGPoint(x: 6, y: left.y)); horizon.addLine(to: CGPoint(x: s.width - 6, y: left.y))
                g.stroke(horizon, with: .color(.white.opacity(0.18)), lineWidth: 1)
                let c = pt(f)
                g.fill(Path(ellipseIn: CGRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)),
                       with: .radialGradient(Gradient(colors: [Color(hex: 0xFDE047).opacity(0.7), .clear]), center: c, startRadius: 2, endRadius: 16))
                g.fill(Path(ellipseIn: CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11)), with: .color(Color(hex: 0xFFF7C2)))
            }
            VStack {
                Spacer()
                if polar {
                    Text("Полярный день").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).fixedSize()
                } else {
                    HStack {
                        timeLabel("sunrise.fill", day.sunrise, d)
                        Spacer()
                        if size.isWide {
                            Text("до заката \(Self.span(day.sunset.timeIntervalSince(now)))").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1).fixedSize()
                            Spacer()
                        }
                        timeLabel("sunset.fill", day.sunset, d)
                    }
                }
            }
            .padding(10)
        }
    }

    private func nightView(_ sunrise: Date?, _ d: WeatherData, now: Date) -> some View {
        let age = Moon.age(now)
        return ZStack {
            LinearGradient(colors: [Color(hex: 0x050816), Color(hex: 0x141B33)], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 12) {
                MoonView(age: age).frame(width: 52, height: 52).shadow(color: Color(hex: 0xE2E8F0).opacity(0.35), radius: 10)
                if size.isWide {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Moon.name(age)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                        Text("Освещена на \(Int((Moon.illumination(age) * 100).rounded()))%").font(.system(size: 10)).foregroundStyle(Palette.textSecondary)
                        if let sunrise { Text("Восход в \(d.clock(sunrise))").font(.system(size: 10)).foregroundStyle(Palette.textSecondary) }
                    }
                }
            }
            if !size.isWide {
                VStack { Spacer(); Text(Moon.name(age)).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8) }
                    .padding(.bottom, 8)
            }
        }
    }

    private func timeLabel(_ symbol: String, _ t: Date, _ d: WeatherData) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).symbolRenderingMode(.multicolor).font(.system(size: 9))
            Text(d.clock(t)).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.9))
        }
        .lineLimit(1).fixedSize()
    }

    static func span(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        return m >= 60 ? String(localized: "\(m / 60) ч \(m % 60) мин") : String(localized: "\(m) мин")
    }
}

/// Луна: возраст 0…1 от новолуния (синодический месяц).
enum Moon {
    static func age(_ d: Date) -> Double {
        // Новолуние 6 января 2000, 18:14 UTC.
        let days = d.timeIntervalSince(Date(timeIntervalSince1970: 947_182_440)) / 86_400
        let f = (days / 29.530588853).truncatingRemainder(dividingBy: 1)
        return f < 0 ? f + 1 : f
    }

    static func illumination(_ age: Double) -> Double { (1 - cos(2 * .pi * age)) / 2 }

    static func name(_ a: Double) -> String {
        switch a {
        case ..<0.03, 0.97...: String(localized: "Новолуние")
        case ..<0.22: String(localized: "Растущий серп")
        case ..<0.28: String(localized: "Первая четверть")
        case ..<0.47: String(localized: "Растущая луна")
        case ..<0.53: String(localized: "Полнолуние")
        case ..<0.72: String(localized: "Убывающая луна")
        case ..<0.78: String(localized: "Последняя четверть")
        default: String(localized: "Убывающий серп")
        }
    }
}

/// Диск луны: тёмная часть едва видна, светлая — по фазе (северное полушарие: растущая справа).
struct MoonView: View {
    let age: Double

    var body: some View {
        Canvas { g, s in
            let r = min(s.width, s.height) / 2
            let c = CGPoint(x: s.width / 2, y: s.height / 2)
            g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Color.white.opacity(0.08)))
            let k = cos(2 * .pi * age)
            let side: Double = age < 0.5 ? 1 : -1
            var lit = Path()
            let steps = 48
            for i in 0...steps {
                let th = -Double.pi / 2 + Double.pi * Double(i) / Double(steps)
                let p = CGPoint(x: c.x + side * r * cos(th), y: c.y + r * sin(th))
                if i == 0 { lit.move(to: p) } else { lit.addLine(to: p) }
            }
            for i in stride(from: steps, through: 0, by: -1) {
                let th = -Double.pi / 2 + Double.pi * Double(i) / Double(steps)
                lit.addLine(to: CGPoint(x: c.x + side * k * r * cos(th), y: c.y + r * sin(th)))
            }
            lit.closeSubpath()
            g.fill(lit, with: .linearGradient(Gradient(colors: [Color(hex: 0xF8FAFC), Color(hex: 0xCBD5E1)]),
                                              startPoint: CGPoint(x: c.x - r, y: c.y - r), endPoint: CGPoint(x: c.x + r, y: c.y + r)))
            // Пара «морей» — луна узнаётся.
            g.clip(to: lit)
            for (dx, dy, rr) in [(-0.25, -0.2, 0.22), (0.2, 0.15, 0.16), (-0.05, 0.35, 0.12)] {
                g.fill(Path(ellipseIn: CGRect(x: c.x + dx * r - rr * r, y: c.y + dy * r - rr * r, width: 2 * rr * r, height: 2 * rr * r)),
                       with: .color(Color(hex: 0x94A3B8).opacity(0.35)))
            }
        }
    }
}

/// Выбор города в настройках: поиск по названию.
struct WeatherCityPicker: View {
    let service: WeatherService?
    var onPick: (WeatherPlace) -> Void = { _ in }
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var searching = false
    @State private var current: WeatherPlace?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Город", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Найти", action: search).buttonStyle(.secondary)
                if searching { ProgressView().controlSize(.small) }
            }
            ForEach(results, id: \.self) { p in
                Button {
                    service?.setPlace(p)
                    current = p
                    onPick(p)
                    results = []
                    query = ""
                } label: {
                    HStack {
                        Text(p.name).font(Typo.body).foregroundStyle(Palette.textPrimary)
                        Text(p.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { current = service?.place }
    }

    private func search() {
        let q = query
        searching = true
        Task {
            results = await WeatherService.search(q)
            searching = false
        }
    }
}
