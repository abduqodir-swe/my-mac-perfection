import AppKit
import Core
import SwiftUI

/// Вид HUD: в острове или отдельно на экране.
enum HUDForm: String, CaseIterable, Identifiable {
    case blocks, bar, rim, digit, capsule, vertical, ring, edge
    var id: String { rawValue }

    /// Рисуется в острове; остальные — тосты вне его.
    var inIsland: Bool { self == .blocks || self == .bar || self == .rim }

    var title: String {
        switch self {
        case .blocks: String(localized: "Блоки")
        case .bar: String(localized: "Полоска")
        case .rim: String(localized: "Кромка острова")
        case .digit: String(localized: "Крупная цифра")
        case .capsule: String(localized: "Капсула")
        case .vertical: String(localized: "Планка")
        case .ring: String(localized: "Кольцо")
        case .edge: String(localized: "Край экрана")
        }
    }
}

/// Цвет шкалы, когда гибридный выключен.
enum HUDColor: String, CaseIterable, Identifiable {
    case white, tint, gradient, neon, artwork
    var id: String { rawValue }

    var title: String {
        switch self {
        case .white: String(localized: "Белый")
        case .tint: String(localized: "Цветной")
        case .gradient: String(localized: "Градиент")
        case .neon: String(localized: "Неон")
        case .artwork: String(localized: "Под обложку")
        }
    }
}

enum HUDGlow: String, CaseIterable, Identifiable {
    case none, soft, strong
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "Нет")
        case .soft: String(localized: "Мягкое")
        case .strong: String(localized: "Сильное")
        }
    }
}

enum HUDArrival: String, CaseIterable, Identifiable {
    case instant, slide, spring, blur, drop
    var id: String { rawValue }

    var title: String {
        switch self {
        case .instant: String(localized: "Сразу")
        case .slide: String(localized: "Выезд")
        case .spring: String(localized: "Пружина")
        case .blur: String(localized: "Из размытия")
        case .drop: String(localized: "Капля")
        }
    }
}

enum HUDBackdrop: String, CaseIterable, Identifiable {
    case none, glass, black
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "Без фона")
        case .glass: String(localized: "Стекло")
        case .black: String(localized: "Чёрный")
        }
    }
}

enum HUDPlace: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
    var id: String { rawValue }

    /// Стороны экрана — для линии вдоль края углов не бывает.
    static let sides: [HUDPlace] = [.top, .bottom, .left, .right]

    var title: String {
        switch self {
        case .topLeft: String(localized: "Слева сверху")
        case .top: String(localized: "Сверху")
        case .topRight: String(localized: "Справа сверху")
        case .left: String(localized: "Слева")
        case .right: String(localized: "Справа")
        case .bottomLeft: String(localized: "Слева снизу")
        case .bottom: String(localized: "Снизу")
        case .bottomRight: String(localized: "Справа снизу")
        }
    }

    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .top: .top
        case .topRight: .topTrailing
        case .left: .leading
        case .right: .trailing
        case .bottomLeft: .bottomLeading
        case .bottom: .bottom
        case .bottomRight: .bottomTrailing
        }
    }

    /// Ближайшая сторона: угол — это боковой край.
    var side: HUDPlace {
        switch self {
        case .topLeft, .bottomLeft: .left
        case .topRight, .bottomRight: .right
        default: self
        }
    }

    /// Откуда выезжает тост: из-за ближайшего края.
    var entry: CGSize {
        switch side {
        case .left: CGSize(width: -90, height: 0)
        case .right: CGSize(width: 90, height: 0)
        case .top: CGSize(width: 0, height: -90)
        default: CGSize(width: 0, height: 90)
        }
    }
}

/// Выбранный вид HUD целиком. Настройки лежат в `module.hud.*`.
struct HUDLook: Equatable {
    var form: HUDForm = .digit
    /// Цвет по уровню: белый, жёлтый, красный.
    var hybrid = true
    /// Гибридный цвет красит куски шкалы, а не всю её целиком.
    var zones = false
    var color: HUDColor = .white
    var glow: HUDGlow = .strong
    var arrival: HUDArrival = .instant
    var backdrop: HUDBackdrop = .none
    var place: HUDPlace = .bottom

    static let formKey = "module.hud.form", hybridKey = "module.hud.hybrid", zonesKey = "module.hud.zones"
    static let colorKey = "module.hud.color", glowKey = "module.hud.glow", arrivalKey = "module.hud.arrival"
    static let backdropKey = "module.hud.backdrop", placeKey = "module.hud.place"

    static var current: HUDLook { HUDLook(.standard) }

    /// Одноцветная шкала цветом события — кромка острова при зарядке.
    static func plain(glow: HUDGlow) -> HUDLook {
        var l = HUDLook()
        l.hybrid = false
        l.color = .tint
        l.glow = glow
        return l
    }

    init() {}

    init(_ d: UserDefaults) {
        func read<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = d.string(forKey: key) else { return fallback }
            return T(rawValue: raw) ?? fallback
        }
        let def = HUDLook()
        form = read(Self.formKey, def.form)
        hybrid = d.object(forKey: Self.hybridKey) as? Bool ?? def.hybrid
        zones = d.object(forKey: Self.zonesKey) as? Bool ?? def.zones
        color = read(Self.colorKey, def.color)
        glow = read(Self.glowKey, def.glow)
        arrival = read(Self.arrivalKey, def.arrival)
        backdrop = read(Self.backdropKey, def.backdrop)
        place = read(Self.placeKey, def.place)
    }

    /// Вид, который сумеет показать событие. Планке и линии у края некуда написать имя наушников,
    /// а пустая линия не скажет, что звук выключен, — тогда на том же месте встаёт капсула.
    func fitting(_ e: HUDEvent) -> HUDLook {
        var look = self
        switch form {
        case .vertical where e.title != nil: look.form = .capsule
        case .edge where e.title != nil || (e.value ?? 0) <= 0: look.form = .capsule
        default: break
        }
        return look
    }

    /// Вид острова выбран, а острова на экране нет — капсула сверху, на его месте.
    var withoutIsland: HUDLook {
        guard form.inIsland else { return self }
        var look = self
        look.form = .capsule
        look.place = .top
        if look.backdrop == .none { look.backdrop = .black }
        return look
    }
}

/// Что показывает HUD: громкость, яркость, заряд, новое устройство звука.
struct HUDEvent: Equatable {
    /// Вид события: повтор того же вида обновляет значение на месте.
    var kind: String
    var symbol: String
    var tint: Color
    var title: String?
    /// Громкость или яркость, 0…1.
    var level: Double?
    /// Заряд, %.
    var battery: Int?
    var muted = false
    /// Вторая строка: сколько осталось до полного или до разрядки.
    var note: String?
    /// Событие заряда — его показывает `ChargeOverlay`.
    var mood: ChargeMood?

    static let volume = "volume", brightness = "brightness", power = "power", device = "device"

    /// Доля для шкалы: заряд важнее громкости.
    var value: Double? { battery.map { Double($0) / 100 } ?? level }
    var percent: Int? { battery ?? level.map { Int(($0 * 100).rounded()) } }

    /// То же событие для крыльев острова.
    var wings: Wings {
        let trailing: WingValue? = if kind == Self.power { battery.map { .text("\($0)%") } }
            else if muted || (kind == Self.volume && level == 0) { .text(String(localized: "без звука")) }
            else { level.map(WingValue.meter) }
        return Wings(symbol: symbol, tint: tint, leading: title, trailing: trailing,
                     kind: kind == Self.device ? "" : kind,
                     battery: kind == Self.device ? battery : nil)
    }
}

/// Краска шкалы: какой цвет у каждой её точки при этом уровне.
struct HUDInk: Equatable {
    let look: HUDLook
    let value: Double
    var battery = false
    let tint: Color

    init(_ look: HUDLook, value: Double, battery: Bool = false, tint: Color) {
        self.look = look; self.value = min(max(value, 0), 1); self.battery = battery; self.tint = tint
    }

    init(_ look: HUDLook, _ e: HUDEvent) {
        self.init(look, value: e.value ?? 0, battery: e.battery != nil, tint: e.tint)
    }

    enum Zone { case calm, high, peak }

    /// До 75% включительно — спокойно, до 90% — много, выше — предел.
    /// Считаем в целых процентах: громкость читается с погрешностью, а человек видит «75%».
    static func zone(_ v: Double) -> Zone {
        let p = (v * 100).rounded()
        return p <= 75 ? .calm : p <= 90 ? .high : .peak
    }

    static let high = Color(hex: 0xFFD60A), peak = Color(hex: 0xFF453A), charged = Color(hex: 0x30D158)

    /// Шкала раскрашена кусками (а не одним цветом).
    var isZoned: Bool { look.hybrid && look.zones && !battery }
    /// Шкала — плавный переход.
    var isGradient: Bool { !look.hybrid && (look.color == .gradient || look.color == .neon) }

    func color(at p: Double) -> Color {
        if look.hybrid {
            // У заряда всё наоборот: мало — плохо.
            if battery { return value <= 0.15 ? Self.peak : value <= 0.30 ? Self.high : Self.charged }
            return switch Self.zone(look.zones ? p : value) {
            case .calm: .white
            case .high: Self.high
            case .peak: Self.peak
            }
        }
        switch look.color {
        case .white: return .white
        case .tint: return tint
        case .artwork: return ArtworkAccent.latest ?? tint
        case .gradient: return Self.mix((0.31, 0.76, 1.0), (1.0, 0.44, 0.64), p)
        case .neon: return Self.mix((0.13, 0.90, 1.0), (1.0, 0.31, 0.85), p)
        }
    }

    /// Цвет у края заполненной части: им светится шкала и написана цифра.
    var tip: Color { color(at: value) }

    /// Переход на всю длину шкалы: растёт уровень — открывается следующая часть, а не растягивается вся.
    var stops: [Gradient.Stop] {
        if isZoned {
            return [.init(color: .white, location: 0), .init(color: .white, location: 0.75),
                    .init(color: Self.high, location: 0.75), .init(color: Self.high, location: 0.90),
                    .init(color: Self.peak, location: 0.90), .init(color: Self.peak, location: 1)]
        }
        return isGradient ? [.init(color: color(at: 0), location: 0), .init(color: color(at: 1), location: 1)]
            : [.init(color: tip, location: 0), .init(color: tip, location: 1)]
    }

    private static func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ k: Double) -> Color {
        Color(red: a.0 + (b.0 - a.0) * k, green: a.1 + (b.1 - a.1) * k, blue: a.2 + (b.2 - a.2) * k)
    }
}
