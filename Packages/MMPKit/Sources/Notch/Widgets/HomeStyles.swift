import AppKit
import Core
import SwiftUI

/// Вид «Главной» острова — на выбор.
enum HomeStyle: String, CaseIterable, Identifiable {
    /// Тактильные плитки как в Пункте управления: фокус слева, день и три тумблера справа.
    case pad
    /// Рабочий стол: фокус и тумблеры слева, живая Полка и Заметка справа.
    case desk
    /// Два мира: полноцветная карточка обложки/неба слева, панель дня и действия справа.
    case split
    /// Широкий: 2–4 равных слота виджетов в ряд.
    case duo
    /// Как экран блокировки: крупное время и компликации прямо на чёрном.
    case lock
    /// Бенто-сетка 6×2 с героем 2×2 и плитками четырёх размеров.
    case bento

    var id: String { rawValue }
    var title: String {
        switch self {
        case .pad: String(localized: "Пульт")
        case .desk: String(localized: "home.style.desk", defaultValue: "Рабочий стол")
        case .split: String(localized: "Два мира")
        case .duo: String(localized: "Виджеты в ряд")
        case .lock: String(localized: "Экран блокировки")
        case .bento: String(localized: "Бенто с героем")
        }
    }

    /// Переход со старых удалённых видов на ближайший аналог.
    static func resolved(_ raw: String?) -> HomeStyle {
        if let raw, let direct = HomeStyle(rawValue: raw) { return direct }
        if raw == "cards" { return .duo }
        return .pad
    }
}

extension IslandPrefs {
    static let homeStyleKey = "module.notch.homeStyle"
    static let heroPinKey = "module.notch.heroPin"

    static var homeStyle: HomeStyle {
        get { HomeStyle.resolved(UserDefaults.standard.string(forKey: homeStyleKey)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: homeStyleKey) }
    }

    /// Герой, закреплённый вручную (nil — «Авто»: остров выбирает сам).
    static var heroPin: String? {
        get { UserDefaults.standard.string(forKey: heroPinKey) }
        set { UserDefaults.standard.set(newValue, forKey: heroPinKey) }
    }
}

/// Виджет одной строкой: для пилюль, строк сводки и компликаций.
struct WidgetGlance: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color
    var glance: IslandExtras.Glance
}

extension IslandModel {
    /// Размер раскрытой «Главной» — у каждого вида свой.
    var homeSize: CGSize {
        switch IslandPrefs.homeStyle {
        case .pad: PadHome.size(self)
        case .desk: DeskHome.size(self)
        case .split: SplitHome.size(self)
        case .duo: DuoHome.size(self)
        case .lock: LockHome.size(self)
        case .bento: BentoHome.size(self)
        }
    }

    /// Вид виджета по имени (свой или модульный).
    func entry(_ id: String) -> WidgetEntry? { WidgetEntry.entry(id) }

    /// Сводки выбранных виджетов в порядке пользователя.
    var glances: [WidgetGlance] { homeIDs.compactMap { glance($0) } }

    /// Сводка виджета: живое значение, подробность, доля и важность сейчас.
    func glance(_ id: String, now: Date = Date()) -> WidgetGlance? {
        if let w = IslandExtras.shared.widgets.first(where: { $0.id == id }) {
            return WidgetGlance(id: id, title: w.title, symbol: w.symbol, tint: w.tint, glance: w.glance?() ?? .init(value: w.title))
        }
        guard let b = BuiltinWidget(rawValue: id) else { return nil }
        return WidgetGlance(id: id, title: b.title, symbol: b.symbol, tint: b.tint, glance: builtinGlance(b, now: now))
    }

    private func builtinGlance(_ b: BuiltinWidget, now: Date) -> IslandExtras.Glance {
        switch b {
        case .player:
            guard let i = player?.info else { return .init(value: String(localized: "Ничего не играет")) }
            let p = i.duration.flatMap { d in i.position(at: now).map { d > 0 ? $0 / d : 0 } }
            return .init(value: i.title, detail: i.artist, progress: p, relevance: i.playing ? 55 : 15)
        case .calendar:
            if calendar?.access == .denied { return .init(value: String(localized: "Нет доступа")) }
            guard let e = (calendar?.events ?? []).first(where: { !$0.allDay && $0.end > now }) else {
                return .init(value: String(localized: "Сегодня встреч нет"), detail: now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLocale.current)))
            }
            let mins = e.start.timeIntervalSince(now) / 60
            let rel: Double = e.isNow(now) ? 85 : (mins <= 10 ? 90 : (mins <= 30 ? 70 : 10))
            let span = e.end.timeIntervalSince(e.start)
            let prog: Double? = e.isNow(now) ? now.timeIntervalSince(e.start) / max(span, 1) : (mins <= 60 ? 1 - mins / 60 : nil)
            return .init(value: CalendarWidget.until(e, now: now), detail: e.title, progress: prog, relevance: rel)
        case .timer:
            guard let t = timer else { return .init(value: String(localized: "Таймер")) }
            guard t.isActive else { return .init(value: IslandTimer.format(t.duration), detail: String(localized: "Запустить")) }
            let left = t.remaining(at: now)
            let running: Bool = { if case .running = t.state { return true } else { return false } }()
            let rel: Double = t.state == .finished ? 100 : (running ? (left <= 300 ? 80 : 65) : 40)
            return .init(value: t.state == .finished ? String(localized: "Время вышло") : IslandTimer.format(left),
                         detail: t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : (running ? String(localized: "Идёт") : String(localized: "Пауза")),
                         progress: 1 - t.progress(at: now), relevance: rel)
        case .weather:
            guard let d = hub?.weather.data else { return .init(value: "—", detail: String(localized: "Погода загружается")) }
            let sky = Sky(code: d.code)
            let rainSoon = d.hours.prefix(3).contains { [.rain, .drizzle, .thunder, .snow].contains(Sky(code: $0.code)) }
            let lohi = d.days.first.map { " · ↑\(WeatherUnits.deg($0.max)) ↓\(WeatherUnits.deg($0.min))" } ?? ""
            return .init(value: WeatherUnits.deg(d.temp), detail: (hub?.weather.place?.name ?? "") + " · " + sky.title + lohi,
                         relevance: rainSoon ? 50 : 20)
        case .sun:
            guard let d = hub?.weather.data, let today = d.today(now) else { return .init(value: "—") }
            if today.polar {
                // Полярный день или ночь: времени восхода и заката нет.
                if d.isDay(at: now) { return .init(value: String(localized: "Полярный день"), relevance: 5) }
                return .init(value: Moon.name(Moon.age(now)), detail: d.nextSunrise(after: now).map { String(localized: "восход \(d.clock($0))") },
                             progress: Moon.illumination(Moon.age(now)))
            }
            if now < today.sunrise { return .init(value: String(localized: "восход \(d.clock(today.sunrise))"), detail: Moon.name(Moon.age(now))) }
            if now < today.sunset {
                let f = now.timeIntervalSince(today.sunrise) / today.sunset.timeIntervalSince(today.sunrise)
                let left = today.sunset.timeIntervalSince(now)
                return .init(value: String(localized: "закат \(d.clock(today.sunset))"),
                             detail: String(localized: "до заката \(SunMoonWidget.span(left))"), progress: f, relevance: left < 1800 ? 45 : 5)
            }
            let next = d.nextSunrise(after: now)
            return .init(value: Moon.name(Moon.age(now)), detail: next.map { String(localized: "восход \(d.clock($0))") },
                         progress: Moon.illumination(Moon.age(now)))
        case .clocks:
            guard let z = WorldClocks.zones.first, let tz = TimeZone(identifier: z) else { return .init(value: String(localized: "Нет городов")) }
            return .init(value: WidgetTime.short(now, tz), detail: WorldClocks.name(z) + " · " + WorldClocks.offset(tz, at: now), relevance: 5)
        case .rates:
            guard let r = hub?.rates, let code = RatesService.list.first, let v = r.today[code] else { return .init(value: "—", detail: String(localized: "Курсы загружаются")) }
            var detail = String(localized: "1 \(code) в \(RatesService.base)")
            if let p = r.yesterday[code], p > 0 {
                let pct = (v - p) / p * 100
                detail += " · " + (pct >= 0 ? "▲" : "▼") + RatesService.percent(abs(pct))
            }
            return .init(value: RatesService.format(v), detail: detail, relevance: 5)
        case .note:
            let text = UserDefaults.standard.string(forKey: "module.notch.note") ?? ""
            let first = text.split(separator: "\n").first.map(String.init) ?? ""
            return .init(value: first.isEmpty ? String(localized: "Пусто") : first, detail: text.isEmpty ? String(localized: "Щёлкни, чтобы написать") : nil, relevance: text.isEmpty ? 0 : 10)
        case .shelf:
            let n = shelfCount
            return .init(value: n == 0 ? String(localized: "Пусто") : ShelfView.summary(n), detail: shelf?.items.last?.name, relevance: n > 0 ? 20 : 0)
        case .agents:
            guard let s = agents?.headline else { return .init(value: String(localized: "Отдыхают")) }
            let rel: Double = { switch s.state { case .waiting: 95; case .working: 25; case .done: 0 } }()
            return .init(value: AgentsWidget.state(s), detail: s.name + " · " + s.project, relevance: rel)
        }
    }

    /// Кого остров сам сделал бы героем сейчас: самый важный из выбранных; ничего не происходит — первый в списке.
    var autoHero: String? {
        let list = glances
        guard let best = list.max(by: { $0.glance.relevance < $1.glance.relevance }) else { return nil }
        return best.glance.relevance > 0 ? best.id : list.first?.id
    }

    /// Герой: закреплённый вручную, иначе выбранный автоматически (с удержанием, чтобы не мигал).
    var hero: String? {
        if let pin = IslandPrefs.heroPin, homeIDs.contains(pin) { return pin }
        if let h = heroHeld, homeIDs.contains(h) { return h }
        return autoHero
    }

    /// Пересчитать автогероя. Новый сменяет прежнего не чаще раза в 30 с (срочное — сразу)
    /// и никогда, пока курсор на открытой «Главной».
    func updateHero(now: Date = Date()) {
        guard let next = autoHero else { heroHeld = nil; return }
        guard next != heroHeld else { return }
        if content == .home, hovering, heroHeld != nil { return }
        let urgent = (glance(next, now: now)?.glance.relevance ?? 0) >= 80
        if heroHeld == nil || urgent || now.timeIntervalSince(heroSince) > 30 {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) { heroHeld = next }
            heroSince = now
        }
    }

    /// Закрепить героя вручную или вернуть «Авто» (nil).
    func pinHero(_ id: String?) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
            IslandPrefs.heroPin = id
            if let id { heroHeld = id }
            widgetsChanged()
        }
        Haptics.tap()
    }

    /// Виджет показывают или убрали — модульному включить замеры (процессор, заряд).
    func watchWidget(_ id: String, _ on: Bool) {
        IslandExtras.shared.widgets.first { $0.id == id }?.watch?(on)
    }
}

/// «Главная»: вид по настройке.
struct HomeView: View {
    let model: IslandModel

    var body: some View {
        let _ = model.tick
        Group {
            switch IslandPrefs.homeStyle {
            case .pad: PadHome(model: model)
            case .desk: DeskHome(model: model)
            case .split: SplitHome(model: model)
            case .duo: DuoHome(model: model)
            case .lock: LockHome(model: model)
            case .bento: BentoHome(model: model)
            }
        }
        .id(IslandPrefs.homeStyle)
        .onAppear { model.updateHero() }
    }
}

/// Скорость появления «Главной»: задержки каскада и длительность пружин умножаются на общий множитель.
/// Ползунок в настройках: 0 — почти мгновенно, 1 — медленно и торжественно.
enum HomeAnim {
    static let key = "module.notch.homeAnim"
    static var value: Double { UserDefaults.standard.object(forKey: key) as? Double ?? 0.3 }
    /// 0 → ×0,15, 0,3 → ×0,6, 0,5 → ×0,9, 1 → ×1,65.
    static var k: Double { 0.15 + 1.5 * value }

    static func spring(_ response: Double, _ damping: Double, delay: Double = 0) -> Animation {
        .spring(response: max(response * min(k, 1.2), 0.18), dampingFraction: damping).delay(delay * k)
    }

    static func ease(_ duration: Double, delay: Double = 0) -> Animation {
        .easeOut(duration: max(duration * k, 0.08)).delay(delay * k)
    }
}

/// Что под курсором острова. Курсор (model.pointer) читает только этот невидимый вид,
/// а наружу уходит лишь смена ключа — «Главная» не пересчитывается на каждое движение мыши.
struct PointerKeyProbe: View {
    let model: IslandModel
    let frames: [String: CGRect]
    /// Насколько расширить рамки для попадания.
    var grow: CGFloat = 0
    @Binding var key: String?

    var body: some View {
        let k = Self.key(model.pointer, frames: frames, grow: grow)
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: k, initial: true) { _, new in
                if key != new { key = new }
            }
    }

    static func key(_ p: CGPoint?, frames: [String: CGRect], grow: CGFloat) -> String? {
        guard let p else { return nil }
        return frames.first { $0.value.insetBy(dx: -grow, dy: -grow).contains(p) }?.key
    }
}
