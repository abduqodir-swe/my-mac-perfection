import Foundation
import SwiftUI

// Заставка: 10 стилей часов и 3 классические заставки (звёзды, цифровой дождь, светящиеся потоки). Этот файл собирается дважды — в модуле «Система» (превью в настройках)
// и в самой заставке (.saver), поэтому в нём только SwiftUI и Foundation, без Core.

enum SaverStyle: String, CaseIterable, Codable, Identifiable {
    case flip, neon, minimal, words, analog, island, particles, led, aura, orbit, stars, rain, flurry
    var id: String { rawValue }

    /// Сами часы; остальные — картинка, время по желанию маленьким в углу.
    var isClock: Bool { ![.stars, .rain, .flurry].contains(self) }

    /// Названия и описания — только для настроек приложения (в хосте заставок каталога строк нет, там они не рисуются).
    var title: String {
        switch self {
        case .flip: String(localized: "Перекидные")
        case .neon: String(localized: "Неон")
        case .minimal: String(localized: "Минимал")
        case .words: String(localized: "Словами")
        case .analog: String(localized: "Стрелки")
        case .island: String(localized: "Остров")
        case .particles: String(localized: "Частицы")
        case .led: String(localized: "Табло")
        case .aura: String(localized: "Аура")
        case .orbit: String(localized: "Орбиты")
        case .stars: String(localized: "Звёзды")
        case .rain: String(localized: "Дождь")
        case .flurry: String(localized: "Потоки")
        }
    }

    var about: String {
        switch self {
        case .flip: String(localized: "Перекидные карточки цифр")
        case .neon: String(localized: "Цифры в неоновых трубках")
        case .minimal: String(localized: "Крупные тонкие цифры и дата")
        case .words: String(localized: "Горят слова: «десять минут пятого»")
        case .analog: String(localized: "Циферблат со стрелками")
        case .island: String(localized: "Остров со спящим маскотом")
        case .particles: String(localized: "Цифры из точек, раз в минуту рассыпаются")
        case .led: String(localized: "Точечное табло, как на вокзале")
        case .aura: String(localized: "Цветные пятна и время")
        case .orbit: String(localized: "Часы, минуты и секунды на орбитах")
        case .stars: String(localized: "Полёт сквозь звёзды")
        case .rain: String(localized: "Столбцы символов стекают вниз")
        case .flurry: String(localized: "Светящиеся ленты из центра экрана")
        }
    }

    /// Свой цвет стиля (когда в настройках цвет «Свой у стиля»).
    var defaultAccent: Color {
        switch self {
        case .flip, .minimal, .analog: Color(white: 0.92)
        case .neon: Color(red: 1, green: 0.31, blue: 0.69)
        case .words: Color(red: 1, green: 0.82, blue: 0.48)
        case .island: Color(red: 1, green: 0.69, blue: 0.13)
        case .particles: Color(red: 0.49, green: 0.88, blue: 1)
        case .led: Color(red: 1, green: 0.69, blue: 0.13)
        case .aura: .white
        case .orbit: Color(red: 1, green: 0.69, blue: 0.13)
        case .stars: .white
        case .rain: Color(red: 0.2, green: 0.95, blue: 0.45)
        case .flurry: .white
        }
    }
}

enum SaverAccent: String, CaseIterable, Codable, Identifiable {
    case auto, white, amber, pink, cyan, green, violet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: String(localized: "Свой у стиля")
        case .white: String(localized: "Белый")
        case .amber: String(localized: "Янтарный")
        case .pink: String(localized: "Розовый")
        case .cyan: String(localized: "Голубой")
        case .green: String(localized: "Зелёный")
        case .violet: String(localized: "Фиолетовый")
        }
    }
    var color: Color? {
        switch self {
        case .auto: nil
        case .white: Color(white: 0.94)
        case .amber: Color(red: 1, green: 0.69, blue: 0.13)
        case .pink: Color(red: 1, green: 0.36, blue: 0.66)
        case .cyan: Color(red: 0.45, green: 0.86, blue: 1)
        case .green: Color(red: 0.42, green: 0.93, blue: 0.55)
        case .violet: Color(red: 0.66, green: 0.55, blue: 1)
        }
    }
}

/// Язык надписей на заставке. Хост заставок — чужой процесс: `Bundle.main` там — сам хост, каталог строк
/// приложения ему не виден. Поэтому всё, что заставка рисует словами, — здесь же, на двух языках,
/// а язык интерфейса приложение пишет в screensaver.json.
enum SaverLanguage: String, Codable {
    case ru, en

    /// Язык системы — пока приложение свой не записало.
    static var system: SaverLanguage {
        Locale.preferredLanguages.first?.hasPrefix("ru") == true ? .ru : .en
    }

    var locale: Locale { Locale(identifier: rawValue) }
}

/// Выбор в настройках приложения. Заставка читает его при каждом запуске из файла в домашней папке
/// (хост заставок в песочнице, но читать файлы ему можно).
struct SaverConfig: Codable, Equatable {
    var style: SaverStyle = .flip
    var hour24 = true
    var seconds = false
    var date = true
    var accent: SaverAccent = .auto
    /// У заставок без часов — маленькое время в углу.
    var overlayClock = true
    /// Язык интерфейса приложения («ru»/«en»); нет — как в системе.
    var language: SaverLanguage?

    init() {}

    /// Чтение с умолчаниями: файл от старой версии (без новых полей) не должен сбрасывать выбор.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = (try? c.decodeIfPresent(SaverStyle.self, forKey: .style)) ?? .flip
        hour24 = (try? c.decodeIfPresent(Bool.self, forKey: .hour24)) ?? true
        seconds = (try? c.decodeIfPresent(Bool.self, forKey: .seconds)) ?? false
        date = (try? c.decodeIfPresent(Bool.self, forKey: .date)) ?? true
        accent = (try? c.decodeIfPresent(SaverAccent.self, forKey: .accent)) ?? .auto
        overlayClock = (try? c.decodeIfPresent(Bool.self, forKey: .overlayClock)) ?? true
        language = try? c.decodeIfPresent(SaverLanguage.self, forKey: .language)
    }

    static var url: URL {
        // В песочнице NSHomeDirectory — контейнер, а нужна настоящая домашняя папка.
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/My Mac Perfection/screensaver.json")
    }

    static func load() -> SaverConfig {
        guard let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(SaverConfig.self, from: d) else { return SaverConfig() }
        return c
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }

    var tint: Color { accent.color ?? style.defaultAccent }
    var lang: SaverLanguage { language ?? .system }
}

/// Сама заставка: чёрный фон и выбранный стиль, кадр за кадром (кадры ведёт SwiftUI — для превью в приложении).
struct SaverStage: View {
    let config: SaverConfig
    /// Превью в настройках — без сдвига от выгорания.
    var still = false

    var body: some View {
        // Превью в настройках — 30 кадров: глазу хватает, а процессор не греется.
        // Медленным стилям (слова, табло) — своя частота: кадр меняется, только когда меняется картинка.
        let rate = SaverRender.tickRate(config)
        let fast = rate >= 30
        let interval: Double? = fast ? (still ? 1.0 / 30 : nil) : 1 / rate
        TimelineView(.animation(minimumInterval: interval)) { tl in
            SaverFrame(config: config, date: fast ? tl.date : SaverRender.frameDate(config, tl.date), still: still)
        }
        .ignoresSafeArea()
    }
}

/// Часы для заставки: кадры ведёт таймер самой заставки (animateOneFrame) — на каждом экране свой.
/// TimelineView в хосте заставок на втором мониторе замирал.
@Observable final class SaverTicker {
    nonisolated deinit {}
    var date = Date()
}

struct SaverTicked: View {
    let config: SaverConfig
    let ticker: SaverTicker
    var still = false

    var body: some View {
        SaverFrame(config: config, date: ticker.date, still: still).ignoresSafeArea()
    }
}

/// Один кадр на момент `date`.
struct SaverFrame: View {
    let config: SaverConfig
    let date: Date
    var still = false

    var body: some View {
        Canvas { g, size in
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let t = date.timeIntervalSinceReferenceDate
            var c = g
            if !still {
                // Медленный дрейф против выгорания экрана.
                c.translateBy(x: size.width * 0.012 * sin(t / 97), y: size.height * 0.018 * cos(t / 83))
            }
            SaverRender.draw(config, in: &c, size: size, date: date)
        }
    }
}

// MARK: - Отрисовка

enum SaverRender {
    static func draw(_ cfg: SaverConfig, in g: inout GraphicsContext, size: CGSize, date: Date) {
        let clock = Clock(date: date, hour24: cfg.hour24, lang: cfg.lang)
        switch cfg.style {
        case .flip: flip(cfg, &g, size, clock)
        case .neon: neon(cfg, &g, size, clock)
        case .minimal: minimal(cfg, &g, size, clock)
        case .words: words(cfg, &g, size, clock)
        case .analog: analog(cfg, &g, size, clock)
        case .island: island(cfg, &g, size, clock)
        case .particles: particles(cfg, &g, size, clock)
        case .led: led(cfg, &g, size, clock)
        case .aura: aura(cfg, &g, size, clock)
        case .orbit: orbit(cfg, &g, size, clock)
        case .stars: stars(cfg, &g, size, clock)
        case .rain: rain(cfg, &g, size, clock)
        case .flurry: flurry(cfg, &g, size, clock)
        }
        if !cfg.style.isClock, cfg.overlayClock { cornerClock(cfg, &g, size, clock) }
    }

    // MARK: Частота кадров

    /// Ключ кадра: перерисовывать, только когда он сменился.
    struct FrameKey: Equatable {
        let rate: Int
        let n: Int
    }

    /// Как часто проверять, не пора ли новый кадр: медленным стилям хватает 10 раз в секунду.
    static func tickRate(_ cfg: SaverConfig) -> Double {
        switch cfg.style {
        case .words, .led, .minimal: 10
        default: 30
        }
    }

    /// Сколько кадров в секунду нужно стилю в момент `t`. Дрейф против выгорания — доли точки в секунду,
    /// ему хватает любой частоты.
    static func frameRate(_ cfg: SaverConfig, t: Double) -> Int {
        let frac = t - t.rounded(.down)
        let inMinute = t.truncatingRemainder(dividingBy: 60)
        switch cfg.style {
        case .words: return 1
        // Двоеточие мигает дважды в секунду; с секундами горит всегда.
        case .led: return cfg.seconds ? 1 : 2
        // Мерцание цифры — 0,18 с раз в 11 с.
        case .neon: return t.truncatingRemainder(dividingBy: 11) < 0.2 ? 30 : (cfg.seconds ? 1 : 2)
        // Перекидка — первые 0,55 с после смены цифры.
        case .flip: return frac < 0.6 && (cfg.seconds || inMinute < 1) ? 30 : 1
        case .minimal: return 10
        // Первые 2 с минуты цифры рассыпаются, дальше — лёгкое дрожание.
        case .particles: return inMinute < 2.1 ? 30 : 15
        case .analog, .island, .orbit, .stars, .rain, .flurry, .aura: return 30
        }
    }

    static func frameKey(_ cfg: SaverConfig, t: Double, cap: Int? = nil) -> FrameKey {
        var rate = frameRate(cfg, t: t)
        if let cap { rate = min(rate, cap) }
        return FrameKey(rate: rate, n: Int((t * Double(rate)).rounded(.down)))
    }

    /// Момент начала кадра: одинаковая дата — SwiftUI не перерисовывает холст.
    static func frameDate(_ cfg: SaverConfig, _ date: Date) -> Date {
        let t = date.timeIntervalSinceReferenceDate
        // Стилю нужна вся частота таймера — дату не округляем, иначе дрожание таймера съедает кадры.
        if Double(frameRate(cfg, t: t)) >= tickRate(cfg) { return date }
        let k = frameKey(cfg, t: t)
        return Date(timeIntervalSinceReferenceDate: Double(k.n) / Double(k.rate))
    }

    /// Маленькие часы в правом нижнем углу поверх картинки.
    private static func cornerClock(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let u = min(size.width, size.height * 1.7)
        var s = c.hm
        if cfg.seconds { s += String(format: ":%02d", c.s) }
        if let ap = c.ampm { s += " " + ap }
        let x = size.width - u * 0.035, y = size.height - u * 0.035
        text(&g, s, .system(size: u * 0.034, weight: .light).monospacedDigit(), .white.opacity(0.75),
             at: CGPoint(x: x, y: y - (cfg.date ? u * 0.024 : 0)), anchor: .bottomTrailing)
        if cfg.date {
            text(&g, c.dateText, .system(size: u * 0.014), .white.opacity(0.5), at: CGPoint(x: x, y: y), anchor: .bottomTrailing)
        }
    }

    // MARK: Звёзды

    private static func stars(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let cx = size.width / 2, cy = size.height / 2
        let scale = max(size.width, size.height) * 0.55
        let color = cfg.accent.color ?? .white
        let n = 520
        var paths: [Path] = Array(repeating: Path(), count: 4)
        for i in 0..<n {
            let x = rnd(i, 1) * 2 - 1, y = rnd(i, 2) * 2 - 1
            let speed = 0.16 + 0.1 * rnd(i, 3)
            // Глубина от 1 (далеко) к 0 (у глаз) и снова издалека.
            let z = 1 - (rnd(i, 4) + c.t * speed).truncatingRemainder(dividingBy: 1)
            let zPrev = min(z + speed * 0.06, 1)
            // Совсем далёкие сбиваются в кашу у центра — их не рисуем.
            guard z > 0.02, z < 0.85 else { continue }
            let p = CGPoint(x: cx + x / z * scale * 0.1, y: cy + y / z * scale * 0.1)
            let q = CGPoint(x: cx + x / zPrev * scale * 0.1, y: cy + y / zPrev * scale * 0.1)
            guard p.x > -50, p.x < size.width + 50, p.y > -50, p.y < size.height + 50 else { continue }
            var line = Path()
            line.move(to: q)
            line.addLine(to: p)
            // Четыре слоя яркости — меньше вызовов отрисовки.
            let layer = min(3, Int((1 - z) * 4))
            paths[layer].addPath(line)
        }
        let base = max(1, size.height / 900)
        for (i, path) in paths.enumerated() {
            let k = Double(i + 1) / 4
            g.stroke(path, with: .color(color.opacity(0.25 + 0.75 * k)), style: StrokeStyle(lineWidth: base * (0.6 + 1.8 * k), lineCap: .round))
        }
    }

    // MARK: Цифровой дождь

    private static let rainGlyphs: [String] = (0..<56).map { i in
        i < 46 ? String(UnicodeScalar(0xFF66 + i)!) : String(i - 46)
    }

    private static func rain(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let fs = max(12, size.height / 38)
        let cols = Int(size.width / fs) + 1
        let rows = Int(size.height / fs) + 1
        let color = cfg.tint
        let font = Font.system(size: fs * 0.9, weight: .medium, design: .monospaced)
        // Символы — один раз на кадр, дальше только рисуются.
        let glyphs = rainGlyphs.map { g.resolve(Text($0).font(font).foregroundColor(color)) }
        let heads = rainGlyphs.map { g.resolve(Text($0).font(font).foregroundColor(Color(red: 0.85, green: 1, blue: 0.9))) }
        var headDots = Path()
        for col in 0..<cols {
            let len = 10 + Int(rnd(col, 7) * 22)
            let speed = 6 + rnd(col, 8) * 12
            let cycle = Double(rows + len + Int(rnd(col, 9) * 20))
            let head = Int((rnd(col, 10) * cycle + c.t * speed).truncatingRemainder(dividingBy: cycle))
            let x = (CGFloat(col) + 0.5) * fs
            for k in 0...len {
                let row = head - k
                guard row >= 0, row < rows else { continue }
                // Символ иногда меняется на месте.
                let tick = Int(c.t * (0.6 + rnd(col, row) * 3))
                let gi = Int(rnd(col * 131 + row, tick) * Double(rainGlyphs.count)) % rainGlyphs.count
                let p = CGPoint(x: x, y: (CGFloat(row) + 0.5) * fs)
                if k == 0 {
                    g.draw(heads[gi], at: p)
                    headDots.addEllipse(in: CGRect(x: p.x - fs * 0.5, y: p.y - fs * 0.5, width: fs, height: fs))
                } else {
                    var layer = g
                    layer.opacity = max(0.06, 1 - Double(k) / Double(len)) * 0.9
                    layer.draw(glyphs[gi], at: p)
                }
            }
        }
        g.drawLayer { l in
            l.addFilter(.blur(radius: fs * 0.6))
            l.fill(headDots, with: .color(color.opacity(0.35)))
        }
    }

    // MARK: Светящиеся потоки

    private static func flurry(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let cx = size.width / 2, cy = size.height / 2
        let R = min(size.width, size.height) * 0.5
        let streams = 5
        let samples = 90
        g.drawLayer { l in
            l.blendMode = .plusLighter
            l.addFilter(.blur(radius: R * 0.035))
            for s in 0..<streams {
                let sd = Double(s)
                let baseHue = (c.t * 0.03 + sd / Double(streams)).truncatingRemainder(dividingBy: 1)
                for k in 0..<samples {
                    // Точка ленты — где был источник k шагов назад; старые точки дальше от центра и шире.
                    let age = Double(k) / Double(samples)
                    let tau = c.t - age * 2.2
                    let theta = tau * (0.9 + 0.25 * sd) + sd * 1.3 + sin(tau * 0.37 + sd) * 2.2
                    let r = R * (0.06 + 1.5 * age) * (0.6 + 0.4 * sin(tau * 0.23 + sd * 2))
                    let wob = R * 0.08 * sin(tau * 3.1 + sd + age * 9)
                    let p = CGPoint(x: cx + cos(theta) * r * 1.3 + wob, y: cy + sin(theta * 1.15) * r * 0.8 + wob * 0.6)
                    let rad = R * (0.015 + 0.13 * age)
                    let hue = (baseHue + age * 0.12).truncatingRemainder(dividingBy: 1)
                    let col: Color = cfg.accent.color ?? Color(hue: hue, saturation: 0.85, brightness: 1)
                    l.fill(Path(ellipseIn: CGRect(x: p.x - rad, y: p.y - rad, width: rad * 2, height: rad * 2)),
                           with: .color(col.opacity(0.2 * pow(1 - age, 1.3) + 0.015)))
                }
            }
        }
        // Яркое ядро в центре, откуда выходят ленты.
        g.drawLayer { l in
            l.addFilter(.blur(radius: R * 0.04))
            l.fill(Path(ellipseIn: CGRect(x: cx - R * 0.04, y: cy - R * 0.04, width: R * 0.08, height: R * 0.08)),
                   with: .color(.white.opacity(0.35)))
        }
    }

    struct Clock {
        let date: Date
        let h, m, s: Int
        let frac: Double
        let hour24: Bool
        let lang: SaverLanguage
        let t: Double

        init(date: Date, hour24: Bool, lang: SaverLanguage) {
            self.date = date
            self.lang = lang
            let c = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
            h = c.hour ?? 0; m = c.minute ?? 0; s = c.second ?? 0
            frac = Double(c.nanosecond ?? 0) / 1e9
            self.hour24 = hour24
            t = date.timeIntervalSinceReferenceDate
        }

        var shownHour: Int { hour24 ? h : (h % 12 == 0 ? 12 : h % 12) }
        /// Цифры ЧЧММ(СС) с ведущим нулём.
        func digits(seconds: Bool) -> [Int] {
            var d = [shownHour / 10, shownHour % 10, m / 10, m % 10]
            if seconds { d += [s / 10, s % 10] }
            return d
        }
        var hm: String { String(format: hour24 ? "%02d:%02d" : "%d:%02d", shownHour, m) }
        var ampm: String? { hour24 ? nil : (h < 12 ? "AM" : "PM") }
        var dateText: String {
            // «воскресенье, 29 ноября» / «Sunday, November 29» — порядок и падежи берёт форматтер.
            Self.dateFormatter(lang.locale).string(from: date)
        }
        /// Форматтер дорог: один на язык, а не новый на каждый кадр.
        private nonisolated(unsafe) static var formatters: [String: DateFormatter] = [:]
        private static func dateFormatter(_ locale: Locale) -> DateFormatter {
            if let f = formatters[locale.identifier] { return f }
            let f = DateFormatter()
            f.locale = locale
            f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
            formatters[locale.identifier] = f
            return f
        }
        /// Та же секунда, но на одну раньше — чтобы знать, какая цифра только что сменилась.
        func previous() -> Clock { Clock(date: date.addingTimeInterval(-1), hour24: hour24, lang: lang) }
    }

    private static func text(_ g: inout GraphicsContext, _ s: String, _ font: Font, _ color: Color, at p: CGPoint,
                             anchor: UnitPoint = .center) {
        g.draw(Text(s).font(font).foregroundColor(color), at: p, anchor: anchor)
    }

    private static func dateLine(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ c: Clock, at p: CGPoint, size: CGFloat,
                                 color: Color = Color(white: 0.55)) {
        guard cfg.date else { return }
        text(&g, c.dateText, .system(size: size, weight: .regular), color, at: p)
    }

    // MARK: Перекидные

    private static func flip(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let d = c.digits(seconds: cfg.seconds)
        let p = c.previous().digits(seconds: cfg.seconds)
        let groups = d.count / 2
        let unit = min(size.width / (CGFloat(groups) * 2.25 + CGFloat(groups - 1) * 0.35 + 0.4), size.height / 2.2)
        let cw = unit, ch = unit * 1.45, gap = unit * 0.06, groupGap = unit * 0.35
        let total = CGFloat(d.count) * cw + CGFloat(d.count - groups) * gap + CGFloat(groups - 1) * groupGap
        var x = (size.width - total) / 2
        let y = (size.height - ch) / 2 - (cfg.date ? unit * 0.15 : 0)
        let ink = cfg.accent.color ?? Color(white: 0.9)
        // Перекидка — первые 0,55 с после смены цифры.
        let k = min(c.frac / 0.55, 1)
        for i in 0..<d.count {
            if i > 0 { x += (i % 2 == 0) ? groupGap : gap }
            let rect = CGRect(x: x, y: y, width: cw, height: ch)
            flipCard(&g, rect, new: d[i], old: p[i], k: d[i] == p[i] ? 1 : k, ink: ink)
            x += cw
        }
        if let ap = c.ampm {
            text(&g, ap, .system(size: unit * 0.16, weight: .bold), Color(white: 0.6),
                 at: CGPoint(x: (size.width - total) / 2 + unit * 0.12, y: y + unit * 0.14), anchor: .topLeading)
        }
        dateLine(cfg, &g, c, at: CGPoint(x: size.width / 2, y: y + ch + unit * 0.32), size: unit * 0.17)
    }

    private static func flipCard(_ g: inout GraphicsContext, _ r: CGRect, new: Int, old: Int, k: Double, ink: Color) {
        let hinge = r.midY
        let top = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2)
        let bottom = CGRect(x: r.minX, y: hinge, width: r.width, height: r.height / 2)
        let radius = r.width * 0.09
        func half(_ ctx: inout GraphicsContext, _ digit: Int, _ clipRect: CGRect, scale: CGFloat, shade: Double) {
            ctx.drawLayer { l in
                l.translateBy(x: 0, y: hinge)
                l.scaleBy(x: 1, y: max(scale, 0.0001))
                l.translateBy(x: 0, y: -hinge)
                l.clip(to: Path(clipRect))
                l.fill(Path(roundedRect: r, cornerRadius: radius), with: .color(Color(white: 0.11)))
                l.draw(Text(verbatim: "\(digit)").font(.system(size: r.height * 0.8, weight: .bold)).foregroundColor(ink),
                       at: CGPoint(x: r.midX, y: r.midY + r.height * 0.02), anchor: .center)
                if shade > 0 { l.fill(Path(clipRect), with: .color(.black.opacity(shade))) }
            }
        }
        half(&g, new, top, scale: 1, shade: 0)
        half(&g, k < 1 ? old : new, bottom, scale: 1, shade: 0)
        if k < 0.5 {
            half(&g, old, top, scale: cos(k * .pi), shade: k * 0.6)
        } else if k < 1 {
            half(&g, new, bottom, scale: -cos(k * .pi), shade: (1 - k) * 0.6)
        }
        g.fill(Path(CGRect(x: r.minX, y: hinge - r.height * 0.006, width: r.width, height: r.height * 0.012)), with: .color(.black))
    }

    // MARK: Неон

    /// Сегменты: верх, правый верх, правый низ, низ, левый низ, левый верх, середина.
    private static let segments: [Int: [Bool]] = [
        0: [true, true, true, true, true, true, false], 1: [false, true, true, false, false, false, false],
        2: [true, true, false, true, true, false, true], 3: [true, true, true, true, false, false, true],
        4: [false, true, true, false, false, true, true], 5: [true, false, true, true, false, true, true],
        6: [true, false, true, true, true, true, true], 7: [true, true, true, false, false, false, false],
        8: [true, true, true, true, true, true, true], 9: [true, true, true, true, false, true, true],
    ]

    private static func segmentPaths(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> [Path] {
        let t = w * 0.16, l = h / 2 - t
        let r: [CGRect] = [
            CGRect(x: x + t, y: y, width: w - 2 * t, height: t),
            CGRect(x: x + w - t, y: y + t * 0.6, width: t, height: l),
            CGRect(x: x + w - t, y: y + h / 2 + t * 0.4, width: t, height: l),
            CGRect(x: x + t, y: y + h - t, width: w - 2 * t, height: t),
            CGRect(x: x, y: y + h / 2 + t * 0.4, width: t, height: l),
            CGRect(x: x, y: y + t * 0.6, width: t, height: l),
            CGRect(x: x + t, y: y + h / 2 - t / 2, width: w - 2 * t, height: t),
        ]
        return r.map { Path(roundedRect: $0, cornerRadius: t / 2) }
    }

    private static func neon(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let d = c.digits(seconds: cfg.seconds)
        let groups = d.count / 2
        let dw = min(size.width / (CGFloat(d.count) * 1.35 + CGFloat(groups) * 0.6), size.height * 0.22)
        let dh = dw * 1.8, gap = dw * 0.35, colonW = dw * 0.6
        let total = CGFloat(d.count) * dw + CGFloat(d.count - groups) * gap + CGFloat(groups - 1) * colonW
        var x = (size.width - total) / 2
        let y = (size.height - dh) / 2 - (cfg.date ? dw * 0.2 : 0)
        let color = cfg.tint
        // Раз в ~11 с одна цифра коротко мерцает.
        let flickerSlot = Int(c.t / 11)
        let flickerDigit = flickerSlot % d.count
        let flickering = c.t.truncatingRemainder(dividingBy: 11) < 0.18
        var lit = Path(), dim = Path(), flick = Path()
        for i in 0..<d.count {
            if i > 0 {
                if i % 2 == 0 {
                    let cx = x + colonW / 2
                    let dot = dw * 0.13
                    let on = c.frac < 0.5 || cfg.seconds
                    for cy in [y + dh * 0.32, y + dh * 0.68] {
                        let p = Path(ellipseIn: CGRect(x: cx - dot / 2, y: cy - dot / 2, width: dot, height: dot))
                        if on { lit.addPath(p) } else { dim.addPath(p) }
                    }
                    x += colonW
                } else {
                    x += gap
                }
            }
            let segs = segments[d[i]] ?? []
            for (j, p) in segmentPaths(x, y, dw, dh).enumerated() {
                if segs[j] {
                    if flickering && i == flickerDigit { flick.addPath(p) } else { lit.addPath(p) }
                } else {
                    dim.addPath(p)
                }
            }
            x += dw
        }
        g.fill(dim, with: .color(color.opacity(0.06)))
        let flickOn = Int(c.t * 30) % 3 != 0
        for (path, a) in [(lit, 1.0), (flick, flickOn ? 0.9 : 0.25)] {
            g.drawLayer { l in
                l.addFilter(.blur(radius: dw * 0.22))
                l.fill(path, with: .color(color.opacity(0.85 * a)))
            }
            g.drawLayer { l in
                l.addFilter(.blur(radius: dw * 0.05))
                l.fill(path, with: .color(color.opacity(a)))
            }
            g.fill(path, with: .color(Color.white.opacity(0.55 * a)))
        }
        dateLine(cfg, &g, c, at: CGPoint(x: size.width / 2, y: y + dh + dw * 0.55), size: dw * 0.22, color: color.opacity(0.6))
    }

    // MARK: Минимал

    private static func minimal(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let u = min(size.width, size.height * 1.8)
        let breathe = 0.5 + 0.5 * sin(c.t / 6)
        g.drawLayer { l in
            l.addFilter(.blur(radius: u * 0.12))
            l.fill(Path(ellipseIn: CGRect(x: size.width * 0.55, y: size.height * 0.05, width: u * 0.45, height: u * 0.45)),
                   with: .color(Color(red: 0.25, green: 0.3, blue: 0.6).opacity(0.25 + 0.15 * breathe)))
            l.fill(Path(ellipseIn: CGRect(x: size.width * 0.05, y: size.height * 0.5, width: u * 0.35, height: u * 0.35)),
                   with: .color(Color(red: 0.45, green: 0.25, blue: 0.5).opacity(0.18 + 0.12 * (1 - breathe))))
        }
        let ink = cfg.tint
        let mid = CGPoint(x: size.width / 2, y: size.height / 2 - (cfg.date ? u * 0.03 : 0))
        var s = c.hm
        if cfg.seconds { s += String(format: ":%02d", c.s) }
        text(&g, s, .system(size: u * (cfg.seconds ? 0.17 : 0.22), weight: .ultraLight).monospacedDigit(), ink, at: mid)
        if let ap = c.ampm {
            text(&g, ap, .system(size: u * 0.03, weight: .light), ink.opacity(0.6), at: CGPoint(x: mid.x, y: mid.y - u * 0.15))
        }
        dateLine(cfg, &g, c, at: CGPoint(x: mid.x, y: mid.y + u * 0.15), size: u * 0.028, color: Color(white: 0.5))
    }

    // MARK: Словами

    /// Все слова по порядку; горят нужные (по номеру — «пять» минут и «пять» часов разные).
    private static func wordTokens(_ lang: SaverLanguage) -> [String] {
        switch lang {
        case .ru: ruWords
        case .en: enWords
        }
    }

    private static let ruWords: [String] =
        ["ровно", "без", "пять", "пяти", "десять", "десяти", "четверть", "четверти", "двадцать", "двадцати",
         "двадцать пять", "двадцати пяти", "половина", "минут"]
            + ["час", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять", "одиннадцать", "двенадцать"]
            + ["первого", "второго", "третьего", "четвёртого", "пятого", "шестого", "седьмого", "восьмого", "девятого",
               "десятого", "одиннадцатого", "двенадцатого"]

    /// По-английски: 0 it's, 1 half, 2 quarter, 3 twenty, 4 five, 5 ten, 6 past, 7 to, 8…19 часы, 20 o'clock.
    /// «twenty five» — два слова подряд, как на настоящих часах словами.
    private static let enWords: [String] =
        ["it’s", "half", "quarter", "twenty", "five", "ten", "past", "to"]
            + ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
            + ["o’clock"]

    /// Номера горящих слов. До получаса — от этого часа, после — к следующему.
    private static func phrase(_ c: Clock) -> [Int] {
        var m5 = Int((Double(c.m) / 5).rounded()) * 5
        var h = c.h
        if m5 == 60 { m5 = 0; h += 1 }
        let next = (h + 1) % 12
        switch c.lang {
        case .ru: return ruPhrase(m5, h, next)
        case .en: return enPhrase(m5, h, next)
        }
    }

    /// «десять минут пятого», «половина пятого», «без четверти пять», «ровно пять».
    private static func ruPhrase(_ m5: Int, _ h: Int, _ next: Int) -> [Int] {
        let nom = 14 + (h % 12 == 0 ? 11 : h % 12 - 1)
        let gen = 26 + (next == 0 ? 11 : next - 1)
        let nomNext = 14 + (next == 0 ? 11 : next - 1)
        switch m5 {
        case 0: return [0, nom]
        case 5: return [2, 13, gen]
        case 10: return [4, 13, gen]
        case 15: return [6, gen]
        case 20: return [8, 13, gen]
        case 25: return [10, 13, gen]
        case 30: return [12, gen]
        case 35: return [1, 11, nomNext]
        case 40: return [1, 9, nomNext]
        case 45: return [1, 7, nomNext]
        case 50: return [1, 5, nomNext]
        default: return [1, 3, nomNext]
        }
    }

    /// «it's five o'clock», «it's twenty past four», «it's half past four», «it's quarter to five».
    private static func enPhrase(_ m5: Int, _ h: Int, _ next: Int) -> [Int] {
        let hour = 8 + (h % 12 == 0 ? 11 : h % 12 - 1)
        let nextHour = 8 + (next == 0 ? 11 : next - 1)
        let past = 6, to = 7
        switch m5 {
        case 0: return [0, hour, 20]
        case 5: return [0, 4, past, hour]
        case 10: return [0, 5, past, hour]
        case 15: return [0, 2, past, hour]
        case 20: return [0, 3, past, hour]
        case 25: return [0, 3, 4, past, hour]
        case 30: return [0, 1, past, hour]
        case 35: return [0, 3, 4, to, nextHour]
        case 40: return [0, 3, to, nextHour]
        case 45: return [0, 2, to, nextHour]
        case 50: return [0, 5, to, nextHour]
        default: return [0, 4, to, nextHour]
        }
    }

    /// Раскладка слов по строкам: номер слова и ширина.
    private struct WordsLayout {
        let fontSize: CGFloat
        /// Кегль, которым мерили (после восьми неудачных попыток `fontSize` уже на шаг меньше).
        let fontPt: CGFloat
        let space: CGFloat
        let lineH: CGFloat
        let lines: [[(Int, CGFloat)]]
    }

    /// Раскладка зависит только от размера и языка — считаем один раз, а не каждый кадр.
    private nonisolated(unsafe) static var wordsLayouts: [String: WordsLayout] = [:]

    private static func wordsLayout(_ g: GraphicsContext, _ size: CGSize, _ lang: SaverLanguage, _ tokens: [String]) -> WordsLayout {
        let key = "\(lang.rawValue) \(size.width)x\(size.height)"
        if let l = wordsLayouts[key] { return l }
        let u = min(size.width, size.height * 1.7)
        let maxW = size.width * 0.82
        // Раскладка по строкам; не влезла по высоте — шрифт меньше.
        var fontSize = u * 0.042
        var fontPt = fontSize
        var space = fontSize * 0.55, lineH = fontSize * 1.55
        var lines: [[(Int, CGFloat)]] = [[]]
        for _ in 0..<8 {
            fontPt = fontSize
            let font = Font.system(size: fontSize, weight: .semibold)
            space = fontSize * 0.55
            lineH = fontSize * 1.5
            lines = [[]]
            var w: CGFloat = 0
            for (i, word) in tokens.enumerated() {
                let r = g.resolve(Text(word.uppercased(with: lang.locale)).font(font).foregroundColor(.white))
                let ww = r.measure(in: size).width
                if w + ww > maxW, !(lines.last?.isEmpty ?? true) { lines.append([]); w = 0 }
                lines[lines.count - 1].append((i, ww))
                w += ww + space
            }
            if CGFloat(lines.count + 1) * lineH <= size.height * 0.84 { break }
            fontSize *= 0.9
        }
        let l = WordsLayout(fontSize: fontSize, fontPt: fontPt, space: space, lineH: lineH, lines: lines)
        // Размеров немного (экраны и превью); на всякий случай не копим без конца.
        if wordsLayouts.count > 16 { wordsLayouts.removeAll() }
        wordsLayouts[key] = l
        return l
    }

    private static func words(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let lit = Set(phrase(c))
        let tokens = wordTokens(c.lang)
        let layout = wordsLayout(g, size, c.lang, tokens)
        let fontSize = layout.fontSize, space = layout.space, lineH = layout.lineH, lines = layout.lines
        let font = Font.system(size: layout.fontPt, weight: .semibold)
        let top = (size.height - CGFloat(lines.count) * lineH) / 2
        let color = cfg.tint
        for (li, line) in lines.enumerated() {
            let lw = line.reduce(0) { $0 + $1.1 } + space * CGFloat(line.count - 1)
            var x = (size.width - lw) / 2
            let y = top + CGFloat(li) * lineH + lineH / 2
            for (i, ww) in line {
                let on = lit.contains(i)
                let word = tokens[i].uppercased(with: c.lang.locale)
                let p = CGPoint(x: x + ww / 2, y: y)
                if on {
                    g.drawLayer { l in
                        l.addFilter(.blur(radius: fontSize * 0.35))
                        l.draw(Text(word).font(font).foregroundColor(color), at: p)
                    }
                    g.draw(Text(word).font(font).foregroundColor(color), at: p)
                } else {
                    g.draw(Text(word).font(font).foregroundColor(Color.white.opacity(0.09)), at: p)
                }
                x += ww + space
            }
        }
        if cfg.seconds || cfg.date {
            var s = c.hm
            if cfg.seconds { s += String(format: ":%02d", c.s) }
            if cfg.date { s += "  ·  " + c.dateText }
            text(&g, s, .system(size: fontSize * 0.55, weight: .regular).monospacedDigit(), Color(white: 0.4),
                 at: CGPoint(x: size.width / 2, y: top + CGFloat(lines.count) * lineH + lineH * 0.6))
        }
    }

    // MARK: Стрелки

    private static func analog(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let r = min(size.width, size.height) * 0.38
        let cx = size.width / 2, cy = size.height / 2
        let ink = cfg.accent.color ?? Color(white: 0.92)
        g.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.12)), lineWidth: r * 0.006)
        for i in 0..<60 {
            let a = Double(i) / 60 * 2 * .pi
            let major = i % 5 == 0
            let l = r * (major ? 0.09 : 0.035)
            var p = Path()
            p.move(to: CGPoint(x: cx + sin(a) * (r - l), y: cy - cos(a) * (r - l)))
            p.addLine(to: CGPoint(x: cx + sin(a) * r * 0.985, y: cy - cos(a) * r * 0.985))
            g.stroke(p, with: .color(major ? ink : .white.opacity(0.28)), style: StrokeStyle(lineWidth: r * (major ? 0.018 : 0.006), lineCap: .round))
        }
        for (n, a) in [(12, 0.0), (3, 0.25), (6, 0.5), (9, 0.75)] {
            let ang = a * 2 * .pi
            text(&g, "\(n)", .system(size: r * 0.14, weight: .light), ink.opacity(0.85),
                 at: CGPoint(x: cx + sin(ang) * r * 0.74, y: cy - cos(ang) * r * 0.74))
        }
        if cfg.date {
            let day = Calendar.current.component(.day, from: c.date)
            let box = CGRect(x: cx + r * 0.42, y: cy - r * 0.07, width: r * 0.17, height: r * 0.14)
            g.stroke(Path(roundedRect: box, cornerRadius: r * 0.02), with: .color(.white.opacity(0.25)), lineWidth: 1)
            text(&g, "\(day)", .system(size: r * 0.09, weight: .medium), ink, at: CGPoint(x: box.midX, y: box.midY))
        }
        let sec = Double(c.s) + c.frac
        func hand(_ a: Double, _ len: CGFloat, _ w: CGFloat, _ color: Color, tail: CGFloat = 0.12) {
            var p = Path()
            p.move(to: CGPoint(x: cx - sin(a) * r * tail, y: cy + cos(a) * r * tail))
            p.addLine(to: CGPoint(x: cx + sin(a) * len, y: cy - cos(a) * len))
            g.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round))
        }
        hand((Double(c.h % 12) + Double(c.m) / 60) / 12 * 2 * .pi, r * 0.52, r * 0.045, ink)
        hand((Double(c.m) + sec / 60) / 60 * 2 * .pi, r * 0.8, r * 0.03, ink)
        let orange = Color(red: 1, green: 0.62, blue: 0.04)
        hand(sec / 60 * 2 * .pi, r * 0.9, r * 0.011, orange, tail: 0.2)
        g.fill(Path(ellipseIn: CGRect(x: cx - r * 0.035, y: cy - r * 0.035, width: r * 0.07, height: r * 0.07)), with: .color(orange))
    }

    // MARK: Остров

    private static func island(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let w = min(size.width * 0.46, size.height * 0.95)
        let h = w * 0.21
        let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        let shape = Path(roundedRect: rect, cornerRadius: h / 2)
        let tint = cfg.tint
        g.drawLayer { l in
            l.addFilter(.blur(radius: h * 0.6))
            l.fill(Path(ellipseIn: rect.insetBy(dx: w * 0.1, dy: -h * 0.2)), with: .color(tint.opacity(0.08)))
        }
        g.fill(shape, with: .color(Color(white: 0.04)))
        g.stroke(shape, with: .color(.white.opacity(0.1)), lineWidth: max(1, h * 0.012))
        var s = c.hm
        if cfg.seconds { s += String(format: ":%02d", c.s) }
        text(&g, s, .system(size: h * 0.42, weight: .semibold).monospacedDigit(), .white,
             at: CGPoint(x: rect.minX + h * 0.55, y: rect.midY), anchor: .leading)
        // Маскот спит: капля дышит, глаза закрыты, улетают «z».
        let br = 1 + 0.035 * sin(c.t * 1.3)
        let mr = h * 0.33
        let mc = CGPoint(x: rect.maxX - h * 0.62, y: rect.midY + h * 0.04)
        let body = CGRect(x: mc.x - mr * 1.05, y: mc.y - mr * br, width: mr * 2.1, height: mr * 2 * br)
        g.fill(Path(ellipseIn: body), with: .color(Color(red: 0.16, green: 0.16, blue: 0.2)))
        g.stroke(Path(ellipseIn: body), with: .color(tint), lineWidth: max(1, h * 0.03))
        for dx in [-0.42, 0.42] {
            var eye = Path()
            let ex = mc.x + mr * dx, ey = mc.y - mr * 0.05
            eye.addArc(center: CGPoint(x: ex, y: ey - mr * 0.12), radius: mr * 0.22, startAngle: .degrees(30), endAngle: .degrees(150), clockwise: false)
            g.stroke(eye, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: max(1, mr * 0.09), lineCap: .round))
        }
        for i in 0..<3 {
            let p = (c.t * 0.35 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let zs = h * (0.18 + 0.14 * p)
            text(&g, "z", .system(size: zs, weight: .bold, design: .rounded), .white.opacity((1 - p) * 0.8),
                 at: CGPoint(x: mc.x + mr * 0.9 + p * h * 0.5, y: mc.y - mr - p * h * 0.9))
        }
        if let ap = c.ampm {
            text(&g, ap, .system(size: h * 0.2, weight: .semibold), .white.opacity(0.5),
                 at: CGPoint(x: rect.minX + h * 0.55 + h * 0.42 * 3.3, y: rect.midY), anchor: .leading)
        }
        dateLine(cfg, &g, c, at: CGPoint(x: size.width / 2, y: rect.maxY + h * 0.6), size: h * 0.2)
    }

    // MARK: Частицы и табло — цифры 5 × 7

    private static let font57: [Int: [String]] = [
        0: ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        1: ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        2: ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        3: ["11111", "00010", "00100", "00010", "00001", "10001", "01110"],
        4: ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        5: ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        6: ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        7: ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        8: ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        9: ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
    ]

    /// Клетки (столбец, строка) всех цифр и двоеточий на общей сетке; ширина сетки в клетках.
    private static func grid(_ d: [Int]) -> (cells: [(Int, Int)], colons: [(Int, Int)], width: Int) {
        var cells: [(Int, Int)] = [], colons: [(Int, Int)] = []
        var col = 0
        for (i, digit) in d.enumerated() {
            if i > 0 {
                if i % 2 == 0 { colons += [(col + 1, 2), (col + 1, 4)]; col += 3 } else { col += 1 }
            }
            for (r, row) in (font57[digit] ?? []).enumerated() {
                for (x, ch) in row.enumerated() where ch == "1" { cells.append((col + x, r)) }
            }
            col += 5
        }
        return (cells, colons, col)
    }

    private static func led(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let d = c.digits(seconds: cfg.seconds)
        let (cells, colons, cols) = grid(d)
        let step = min(size.width * 0.8 / CGFloat(cols), size.height * 0.5 / 7)
        let ox = (size.width - CGFloat(cols) * step) / 2, oy = (size.height - 7 * step) / 2 - (cfg.date ? step : 0)
        let color = cfg.tint
        let on = Set(cells.map { $0.0 * 100 + $0.1 })
        var lit = Path(), off = Path()
        let r = step * 0.36
        for x in 0..<cols {
            for y in 0..<7 {
                let p = Path(ellipseIn: CGRect(x: ox + (CGFloat(x) + 0.5) * step - r, y: oy + (CGFloat(y) + 0.5) * step - r, width: 2 * r, height: 2 * r))
                if on.contains(x * 100 + y) { lit.addPath(p) } else { off.addPath(p) }
            }
        }
        let blink = cfg.seconds || c.frac < 0.5
        for (x, y) in colons {
            let p = Path(ellipseIn: CGRect(x: ox + (CGFloat(x) + 0.5) * step - r, y: oy + (CGFloat(y) + 0.5) * step - r, width: 2 * r, height: 2 * r))
            if blink { lit.addPath(p) }
        }
        g.fill(off, with: .color(color.opacity(0.07)))
        g.drawLayer { l in
            l.addFilter(.blur(radius: step * 0.35))
            l.fill(lit, with: .color(color.opacity(0.7)))
        }
        g.fill(lit, with: .color(color))
        dateLine(cfg, &g, c, at: CGPoint(x: size.width / 2, y: oy + 7 * step + step * 1.6), size: step * 0.9, color: color.opacity(0.55))
    }

    /// Простое псевдослучайное число по зерну — частицы ведут себя одинаково в каждом кадре.
    private static func rnd(_ a: Int, _ b: Int) -> Double {
        var x = UInt64(bitPattern: Int64(a &* 73_856_093 ^ b &* 19_349_663))
        x ^= x >> 33; x &*= 0xff51afd7ed558ccd; x ^= x >> 33
        return Double(x % 10_000) / 10_000
    }

    private static func particles(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let now = c.digits(seconds: false)
        let before = Clock(date: c.date.addingTimeInterval(-Double(c.s) - c.frac - 1), hour24: c.hour24, lang: c.lang).digits(seconds: false)
        let a = grid(now), b = grid(before)
        let sub = 2
        let step = min(size.width * 0.78 / CGFloat(a.width), size.height * 0.45 / 7) / CGFloat(sub)
        let ox = (size.width - CGFloat(a.width * sub) * step) / 2, oy = (size.height - CGFloat(7 * sub) * step) / 2
        func point(_ cells: [(Int, Int)], _ i: Int) -> CGPoint {
            let n = cells.count * sub * sub
            let k = i % n, cell = cells[k / (sub * sub)], q = k % (sub * sub)
            return CGPoint(x: ox + (CGFloat(cell.0 * sub + q % sub) + 0.5) * step, y: oy + (CGFloat(cell.1 * sub + q / sub) + 0.5) * step)
        }
        let count = max(a.cells.count, b.cells.count) * sub * sub
        // Первые 2 с минуты: старые цифры рассыпаются и собираются в новые; остальное время — лёгкое дрожание.
        let phase = (Double(c.s) + c.frac) / 2.0
        let e = phase >= 1 ? 1 : (phase < 0.5 ? 2 * phase * phase : 1 - pow(-2 * phase + 2, 2) / 2)
        let color = cfg.tint
        var dots = Path()
        let r = step * 0.34
        let minuteSeed = c.h * 60 + c.m
        for i in 0..<count {
            let to = point(a.cells, i)
            var p = to
            if phase < 1 {
                let from = point(b.cells, i)
                let ctrl = CGPoint(x: size.width * (0.1 + 0.8 * rnd(i, minuteSeed)), y: size.height * (0.1 + 0.8 * rnd(minuteSeed, i)))
                let u = CGFloat(e)
                p = CGPoint(x: (1 - u) * (1 - u) * from.x + 2 * (1 - u) * u * ctrl.x + u * u * to.x,
                            y: (1 - u) * (1 - u) * from.y + 2 * (1 - u) * u * ctrl.y + u * u * to.y)
            }
            let wob = step * 0.12
            p.x += wob * sin(c.t * 1.7 + Double(i))
            p.y += wob * cos(c.t * 1.3 + Double(i) * 0.7)
            dots.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        g.drawLayer { l in
            l.addFilter(.blur(radius: step * 0.5))
            l.fill(dots, with: .color(color.opacity(0.6)))
        }
        g.fill(dots, with: .color(color))
        var below = cfg.seconds ? String(format: "%02d", c.s) : ""
        if cfg.date { below += (below.isEmpty ? "" : "  ·  ") + c.dateText }
        if !below.isEmpty {
            text(&g, below, .system(size: step * 2.2, weight: .regular).monospacedDigit(), color.opacity(0.55),
                 at: CGPoint(x: size.width / 2, y: oy + CGFloat(7 * sub) * step + step * 5))
        }
    }

    // MARK: Аура

    private static func aura(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let u = min(size.width, size.height * 1.7)
        let blobs: [(Double, Double, Color)] = [
            (0.3, 0.4, Color(red: 0.36, green: 0.55, blue: 1)), (0.7, 0.6, Color(red: 0.69, green: 0.42, blue: 1)),
            (0.5, 0.3, Color(red: 1, green: 0.54, blue: 0.4)), (0.35, 0.7, Color(red: 0.25, green: 0.85, blue: 0.75)),
        ]
        g.drawLayer { l in
            l.addFilter(.blur(radius: u * 0.11))
            for (i, b) in blobs.enumerated() {
                let x = size.width * (b.0 + 0.18 * sin(c.t / 9 + Double(i) * 2.1))
                let y = size.height * (b.1 + 0.2 * cos(c.t / 11 + Double(i) * 1.3))
                let r = u * (0.16 + 0.03 * sin(c.t / 5 + Double(i)))
                l.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(b.2.opacity(0.75)))
            }
        }
        let ink = cfg.accent.color ?? .white
        var s = c.hm
        if cfg.seconds { s += String(format: ":%02d", c.s) }
        let mid = CGPoint(x: size.width / 2, y: size.height / 2 - (cfg.date ? u * 0.025 : 0))
        text(&g, s, .system(size: u * (cfg.seconds ? 0.13 : 0.17), weight: .light).monospacedDigit(), ink.opacity(0.92), at: mid)
        dateLine(cfg, &g, c, at: CGPoint(x: mid.x, y: mid.y + u * 0.12), size: u * 0.026, color: ink.opacity(0.7))
    }

    // MARK: Орбиты

    private static func orbit(_ cfg: SaverConfig, _ g: inout GraphicsContext, _ size: CGSize, _ c: Clock) {
        let R = min(size.width, size.height) * 0.42
        let cx = size.width / 2, cy = size.height / 2
        let sec = Double(c.s) + c.frac
        let accent = cfg.accent.color
        let rings: [(CGFloat, Double, Color, CGFloat)] = [
            (R, (Double(c.h % 12) + Double(c.m) / 60) / 12, accent ?? Color(red: 1, green: 0.69, blue: 0.13), R * 0.06),
            (R * 0.72, (Double(c.m) + sec / 60) / 60, accent?.opacity(0.85) ?? Color(red: 0.49, green: 0.88, blue: 1), R * 0.045),
            (R * 0.46, sec / 60, accent?.opacity(0.7) ?? Color(red: 1, green: 0.44, blue: 0.64), R * 0.032),
        ]
        for (r, k, color, pr) in rings {
            g.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.1)), lineWidth: 1)
            let a = k * 2 * .pi - .pi / 2
            // След — дуга за планетой, тает к хвосту.
            for i in 0..<14 {
                let a0 = a - Double(i + 1) * 0.045, a1 = a - Double(i) * 0.045
                var arc = Path()
                arc.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                g.stroke(arc, with: .color(color.opacity(0.5 * (1 - Double(i) / 14))), style: StrokeStyle(lineWidth: pr * 0.7, lineCap: .round))
            }
            let p = CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r)
            let planet = Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: 2 * pr, height: 2 * pr))
            g.drawLayer { l in
                l.addFilter(.blur(radius: pr * 0.9))
                l.fill(planet, with: .color(color))
            }
            g.fill(planet, with: .color(color))
        }
        var s = c.hm
        if cfg.seconds { s += String(format: ":%02d", c.s) }
        text(&g, s, .system(size: R * 0.2, weight: .medium).monospacedDigit(), .white, at: CGPoint(x: cx, y: cy - (cfg.date ? R * 0.04 : 0)))
        if cfg.date {
            text(&g, c.dateText, .system(size: R * 0.065), Color(white: 0.5), at: CGPoint(x: cx, y: cy + R * 0.14))
        }
    }
}
