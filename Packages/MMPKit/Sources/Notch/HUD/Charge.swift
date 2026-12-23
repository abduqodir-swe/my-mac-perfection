import AppKit
import Core
import SwiftUI

/// Что случилось с зарядом.
enum ChargeMood: String, CaseIterable, Identifiable {
    case plugged, unplugged, limit, full, low, critical
    var id: String { rawValue }

    /// Энергия идёт в Mac: поток, пузырьки, бегущий блик.
    var flows: Bool { self == .plugged || self == .limit || self == .full }

    var color: Color {
        switch self {
        case .plugged, .limit, .full: HUDInk.charged
        case .unplugged: .white
        case .low: HUDInk.high
        case .critical: HUDInk.peak
        }
    }

    var symbol: String {
        switch self {
        case .plugged, .limit: "bolt.fill"
        case .unplugged: "bolt.slash.fill"
        case .full: "battery.100.bolt"
        case .low: "battery.25percent"
        case .critical: "battery.0percent"
        }
    }

    /// Сколько держится на экране.
    var seconds: TimeInterval { self == .critical ? 5 : self == .unplugged ? 2.6 : 3.4 }
}

enum ChargeStyle: String, CaseIterable, Identifiable {
    case stream, pill, liquid, battery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .stream: String(localized: "Поток в остров")
        case .pill: String(localized: "Пилюля")
        case .liquid: String(localized: "Жидкость")
        case .battery: String(localized: "Батарейка")
        }
    }
}

enum ChargeEffect: String, CaseIterable, Identifiable {
    case sparks, edge, wave, none
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sparks: String(localized: "Искры")
        case .edge: String(localized: "Свет по краям")
        case .wave: String(localized: "Волна от разъёма")
        case .none: String(localized: "Без эффекта")
        }
    }
}

enum ChargePlace: String, CaseIterable, Identifiable {
    case top, center, bottom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: String(localized: "Сверху")
        case .center: String(localized: "В центре")
        case .bottom: String(localized: "Снизу")
        }
    }
}

/// Настройки зарядки: вид, эффект и события. Лежат в `module.hud.charge.*`.
struct ChargePrefs: Equatable {
    var style: ChargeStyle = .stream
    var effect: ChargeEffect = .sparks
    var place: ChargePlace = .top
    var plug = true
    var unplug = true
    var full = true
    var limitOn = true
    var limit = 80
    var lowOn = true
    var low = 20
    var criticalOn = true
    var critical = 5

    static let styleKey = "module.hud.charge.style", effectKey = "module.hud.charge.effect", placeKey = "module.hud.charge.place"
    static let plugKey = "module.hud.charge.plug", unplugKey = "module.hud.charge.unplug", fullKey = "module.hud.charge.full"
    static let limitOnKey = "module.hud.charge.limitOn", limitKey = "module.hud.charge.limit"
    static let lowOnKey = "module.hud.charge.lowOn", lowKey = "module.hud.charge.low"
    static let criticalOnKey = "module.hud.charge.criticalOn", criticalKey = "module.hud.charge.critical"

    static var current: ChargePrefs { ChargePrefs(.standard) }

    init() {}

    init(_ d: UserDefaults) {
        let def = ChargePrefs()
        func on(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
        func level(_ key: String, _ fallback: Int) -> Int { min(max(d.object(forKey: key) as? Int ?? fallback, 1), 99) }
        style = d.string(forKey: Self.styleKey).flatMap { ChargeStyle(rawValue: $0) } ?? def.style
        effect = d.string(forKey: Self.effectKey).flatMap { ChargeEffect(rawValue: $0) } ?? def.effect
        place = d.string(forKey: Self.placeKey).flatMap { ChargePlace(rawValue: $0) } ?? def.place
        plug = on(Self.plugKey, def.plug)
        unplug = on(Self.unplugKey, def.unplug)
        full = on(Self.fullKey, def.full)
        limitOn = on(Self.limitOnKey, def.limitOn)
        limit = level(Self.limitKey, def.limit)
        lowOn = on(Self.lowOnKey, def.lowOn)
        low = level(Self.lowKey, def.low)
        criticalOn = on(Self.criticalOnKey, def.criticalOn)
        critical = level(Self.criticalKey, def.critical)
    }

    /// Какое событие случилось между двумя состояниями питания; nil — показывать нечего.
    func mood(from was: PowerState, to now: PowerState) -> ChargeMood? {
        guard now.hasBattery else { return nil }
        if now.onAC != was.onAC {
            // Подключили уже полный Mac — «Заряжено», а не «Подключено».
            if now.onAC { return plug ? (now.percent >= 100 ? .full : .plugged) : nil }
            return unplug ? .unplugged : nil
        }
        if now.onAC {
            func reached(_ n: Int) -> Bool { was.percent < n && now.percent >= n }
            if full, reached(100) { return .full }
            if limitOn, reached(limit) { return .limit }
        } else {
            func fell(_ n: Int) -> Bool { was.percent > n && now.percent <= n }
            if criticalOn, fell(critical) { return .critical }
            if lowOn, fell(low) { return .low }
        }
        return nil
    }
}

extension HUDEvent {
    /// Событие заряда. `minutes` — до полного (от сети) или до разрядки; система знает их не всегда.
    static func charge(_ mood: ChargeMood, percent: Int, charging: Bool = true, minutes: Int? = nil) -> HUDEvent {
        let title = switch mood {
        case .plugged: charging ? String(localized: "Заряжается") : String(localized: "Подключено")
        case .unplugged: String(localized: "От батареи")
        case .limit, .full: String(localized: "Заряжено")
        case .low, .critical: String(localized: "Мало заряда")
        }
        let time = minutes.flatMap { $0 > 0 ? duration($0) : nil }
        let note: String? = switch mood {
        case .plugged: charging ? time.map { String(localized: "До полного \($0)") } : nil
        case .unplugged: time.map { String(localized: "Хватит на \($0)") }
        case .limit, .full: String(localized: "Можно отключать")
        case .low: time.map { String(localized: "Хватит на \($0)") } ?? String(localized: "Подключи зарядку")
        case .critical: String(localized: "Подключи зарядку")
        }
        return HUDEvent(kind: power, symbol: mood.symbol, tint: mood.color, title: title, battery: percent, note: note, mood: mood)
    }

    /// «5 ч 10 мин» на языке приложения.
    private static func duration(_ minutes: Int) -> String {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ru")
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }
}
