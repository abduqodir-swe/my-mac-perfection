import Foundation

/// Когда лицу верить нельзя, как бы хорошо оно ни совпало. Живёт в памяти: после перезапуска приложения
/// всё равно нужен Touch ID.
nonisolated struct FacePolicy: Sendable {
    /// Столько раз подряд не узнали — дальше только пароль или Touch ID.
    static let maxMisses = 5
    /// Столько часов без пароля и Touch ID — тоже.
    static let maxAge: TimeInterval = 48 * 3600

    private(set) var misses = 0
    /// Пароль ввели, а Mac не открылся: в этой блокировке больше не пробуем, чтобы система не заперла учётную запись.
    private(set) var refused = false
    /// Сколько блокировок подряд пароль не подошёл.
    private(set) var refusals = 0
    private var hand: Date

    init(now: Date) { hand = now }

    func allows(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(hand)
        // Часы перевели назад — не доверяем.
        return misses < Self.maxMisses && !refused && refusals < 2 && age >= 0 && age < Self.maxAge
    }

    mutating func missed() { misses += 1 }
    mutating func passwordFailed() { refused = true; refusals += 1 }

    /// Mac открыт. Нашим вводом — счётчик ошибок пароля обнуляется; руками — обнуляется всё, кроме него.
    mutating func unlocked(byFace: Bool, now: Date) {
        misses = 0
        refused = false
        if byFace { refusals = 0 } else { hand = now }
    }

    /// Пароль записали заново.
    mutating func passwordChanged() { refused = false; refusals = 0 }
    /// Пора просить обновить пароль.
    var stale: Bool { refusals >= 2 }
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
