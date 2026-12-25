import Foundation

/// Когда лицу верить нельзя, как бы хорошо оно ни совпало. Счётчики живут в памяти: приложение, запущенное на
/// запертом экране, молчит, пока его не откроют руками, так что перезапуском их не обнулить. Двое суток переживают перезапуск.
nonisolated struct FacePolicy: Sendable {
    /// Столько раз подряд не узнали — дальше только пароль или Touch ID.
    static let maxMisses = 5
    /// Столько поисков с лицом в кадре, но без ответа — тоже: иначе фото можно подбирать всю ночь.
    static let maxVain = 10
    /// Столько часов без пароля и Touch ID — тоже.
    static let maxAge: TimeInterval = 48 * 3600

    enum Opened: Sendable { case face, hand, unclear }

    private(set) var misses = 0
    private(set) var vain = 0
    /// Пароль ввели, а Mac не открылся: в этой блокировке больше не пробуем, чтобы система не заперла учётную запись.
    private(set) var refused = false
    /// Сколько блокировок подряд пароль не подошёл.
    private(set) var refusals = 0
    /// Когда хозяин последний раз вошёл паролем или Touch ID.
    private(set) var hand: Date

    init(hand: Date) { self.hand = hand }

    /// После запуска: Mac включали позже — значит, пароль тогда и ввели. Запись из будущего — часы переводили, ей не верим.
    static func lastHand(saved: Date?, boot: Date, now: Date) -> Date {
        guard let saved, saved <= now else { return boot }
        return max(saved, boot)
    }

    func allows(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(hand)
        // Часы перевели назад — не доверяем.
        return misses < Self.maxMisses && vain < Self.maxVain && !refused && refusals < 2 && age >= 0 && age < Self.maxAge
    }

    mutating func missed() { misses += 1 }
    /// Лицо было, а ни узнать, ни поверить не вышло.
    mutating func searchedInVain() { vain += 1 }
    mutating func passwordFailed() { refused = true; refusals += 1 }

    /// Mac открыт. Нашим вводом — счётчик ошибок пароля обнуляется; руками — отсчёт двух суток начинается заново;
    /// не поймёшь (пароль ввели мы, а открылось не сразу) — ни то ни другое.
    mutating func unlocked(_ how: Opened, now: Date) {
        misses = 0
        vain = 0
        refused = false
        switch how {
        case .face: refusals = 0
        case .hand: hand = now
        case .unclear: break
        }
    }

    /// Пароль записали заново.
    mutating func passwordChanged() { refused = false; refusals = 0 }
    /// Пора просить обновить пароль.
    var stale: Bool { refusals >= 2 }
}

/// Открыть записанные лица после запуска — один раз и только на открытом экране. Приложение могло запуститься на
/// запертом: тогда лицо молчит, пока Mac не откроют руками. Не вышло на открытом экране — до следующего запуска не повторяем.
nonisolated struct FaceStart: Sendable {
    private var wanted: Bool
    init(needed: Bool) { wanted = needed }

    /// true — открывать сейчас.
    mutating func due(open: Bool) -> Bool {
        guard wanted, open else { return false }
        wanted = false
        return true
    }

    /// Не открылось: `open` — экран всё ещё открыт, значит, помешала не блокировка.
    mutating func failed(open: Bool) { if !open { wanted = true } }
}

/// Когда на экране блокировки включать камеру. Проснулся дисплей — сразу. Заблокировали сами — от первого
/// движения или клавиши, но не в первую секунду: рука ещё на клавишах, которыми запирали.
nonisolated struct FaceTrigger: Sendable {
    static let grace = 1.0

    private var asleep: Bool
    private var count: UInt64
    /// До этого времени движения не в счёт.
    private var from: Double

    /// `fresh` — дисплей проснулся только что, вместе с блокировкой.
    init(now: Double, count: UInt64, awake: Bool, fresh: Bool) {
        asleep = !awake || fresh
        self.count = count
        from = now + Self.grace
    }

    /// Раз в четверть секунды: `count` меняется от любого нажатия или движения. true — пора искать лицо.
    mutating func tick(now: Double, count c: UInt64, awake: Bool) -> Bool {
        let touched = c != count
        count = c
        guard awake else { asleep = true; return false }
        if asleep { asleep = false; return true }
        return touched && now >= from
    }

    /// Поиск кончился ничем: следующий — от движения через секунду.
    mutating func searched(now: Double) { from = now + Self.grace }
}
