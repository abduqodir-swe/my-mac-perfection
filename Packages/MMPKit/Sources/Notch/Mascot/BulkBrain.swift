import AppKit
import Core
import SwiftUI

/// Что сейчас делает Бульк. Фоновые состояния держатся, пока идёт событие; реакции короткие и сами
/// возвращают его в фон.
enum BulkMood: String, CaseIterable, Identifiable {
    case idle, hover, music, pause, next, timer, breakTime, timeUp, meet, think, wait, agentDone,
         download, downloadDone, drag, shelf, charge, low20, low, full, awake, notif, nod, volume, pods,
         night, wake, away, error, micOff

    var id: String { rawValue }

    var title: String {
        switch self {
        case .idle: String(localized: "Покой")
        case .hover: String(localized: "Наведение")
        case .music: String(localized: "Музыка")
        case .pause: String(localized: "Пауза")
        case .next: String(localized: "Следующий трек")
        case .timer: String(localized: "Таймер / фокус")
        case .breakTime: String(localized: "Перерыв")
        case .timeUp: String(localized: "Время вышло")
        case .meet: String(localized: "Встреча скоро")
        case .think: String(localized: "Агент думает")
        case .wait: String(localized: "Агент ждёт ответа")
        case .agentDone: String(localized: "Агент закончил")
        case .download: String(localized: "Загрузка идёт")
        case .downloadDone: String(localized: "Загрузка готова")
        case .drag: String(localized: "Файл тянут к острову")
        case .shelf: String(localized: "Файл на полку")
        case .charge: String(localized: "Зарядка")
        case .low20: String(localized: "Заряд 20%")
        case .low: String(localized: "Заряд 10%")
        case .full: String(localized: "Заряжен")
        case .awake: String(localized: "Не давать спать")
        case .notif: String(localized: "Уведомление")
        case .nod: String(localized: "Готово (тост)")
        case .volume: String(localized: "Громкость / яркость")
        case .pods: "AirPods"
        case .night: String(localized: "Ночь / сон")
        case .wake: String(localized: "Пробуждение")
        case .away: String(localized: "Долго без дела")
        case .error: String(localized: "Ошибка")
        case .micOff: String(localized: "Микрофон выключен")
        }
    }

    /// Группы для превью в настройках.
    static let groups: [(String, [BulkMood])] = [
        (String(localized: "Остров"), [.idle, .hover, .night, .wake, .away]),
        (String(localized: "Музыка и время"), [.music, .pause, .next, .volume, .pods, .timer, .breakTime, .timeUp, .meet]),
        (String(localized: "ИИ-агент"), [.think, .wait, .agentDone]),
        (String(localized: "Файлы"), [.download, .downloadDone, .drag, .shelf, .nod]),
        (String(localized: "Система"), [.charge, .low20, .low, .full, .awake, .micOff, .notif, .error]),
    ]

    /// Сколько длится реакция; nil — фоновое состояние.
    var duration: Double? {
        switch self {
        case .idle, .music, .timer, .think, .wait, .download, .night, .away, .micOff: nil
        case .hover: 1.6
        case .pause: 1.4
        case .next: 1.0
        case .breakTime: 2.4
        case .timeUp: 2.6
        case .meet: 2.6
        case .agentDone: 2.4
        case .downloadDone: 2.2
        case .drag: 1.6
        case .shelf: 2.6
        case .charge: 2.2
        case .low20: 2.2
        case .low: 2.3
        case .full: 2.0
        case .awake: 2.4
        case .notif: 2.4
        case .nod: 1.2
        case .volume: 1.2
        case .pods: 2.8
        case .wake: 3.0
        case .error: 3.0
        }
    }
}

/// Где Бульк сейчас: в правом крыле, каплей под островом (крылья заняты событием) или спрятан.
/// `shelf` — в полке, раскрытой перетаскиванием файла: маскот ловит файл.
/// `open` — на полоске-лужице внизу открытого острова (только Клякса; остальные в нём прячутся).
enum BulkPlace: Equatable { case wing, under, hidden, shelf, open }

/// Что видно в острове — из этого мозг узнаёт события.
struct BulkSnapshot: Equatable {
    var place: BulkPlace = .wing
    var base: BulkMood = .idle
    var contentKey = ""
    var reaction: BulkMood?
    var volume: Double?
    var musicPlaying = false
    var hasPlayer = false
    var trackKey = ""
    var timerFinished = false
    var timerBreak = false
    var downloading = false
    var shelfCount = 0
    var awake = false
    var dropArmed = false
    var hovering = false
    /// Крыло напротив маскота свободно (там нет обложки, цифр, значка).
    var sideFree = true
    /// Микрофон выключен тумблером «Система → Микрофон»: рот застёгнут на молнию.
    var micMuted = false

    /// Какое событие случилось между двумя снимками — одно на любого маскота.
    static func event(from old: BulkSnapshot, to snap: BulkSnapshot, idle: Bool) -> BulkMood? {
        if let r = snap.reaction, snap.contentKey != old.contentKey { return r }
        if snap.musicPlaying != old.musicPlaying, snap.hasPlayer, old.hasPlayer, !snap.musicPlaying { return .pause }
        if snap.musicPlaying, old.musicPlaying, snap.trackKey != old.trackKey, !old.trackKey.isEmpty { return .next }
        if snap.timerFinished, !old.timerFinished { return .timeUp }
        if snap.timerBreak, !old.timerBreak { return .breakTime }
        if snap.shelfCount > old.shelfCount { return .shelf }
        if snap.dropArmed, !old.dropArmed { return .drag }
        if snap.awake, !old.awake { return .awake }
        if snap.hovering, !old.hovering, snap.place == .wing, idle { return .hover }
        return nil
    }
}

/// Молния вместо рта, пока микрофон выключен: 0 — обычный рот, 1 — застёгнуто.
/// Бегунок едет по рту за 0,4 с; «Уменьшить движение» — сразу. Не зависит от состояния маскота:
/// смена реакции молнию не трогает.
struct MicZip {
    private(set) var value: CGFloat = 0
    private var from: CGFloat = 0
    private var to: CGFloat = 0
    private var t0: Double = 0
    /// Первый снимок острова: молния встаёт на место без анимации.
    private var seen = false
    static let length: Double = 0.4

    /// Застёгнута (или застёгивается).
    var on: Bool { to > 0.5 }
    /// Бегунок ещё едет — нужны частые кадры.
    var moving: Bool { value != to }

    /// Застегнуть или расстегнуть; true — если пошла анимация застёгивания (за ней — кивок).
    @discardableResult
    mutating func set(_ on: Bool, at T: Double, animated: Bool) -> Bool {
        let goal: CGFloat = on ? 1 : 0
        let first = !seen
        seen = true
        guard goal != to else { return false }
        from = value; to = goal; t0 = T
        if !animated || first { value = goal; from = goal; return false }
        return on
    }

    /// Снимок острова: молния по флагу микрофона.
    @discardableResult
    mutating func follow(_ snap: BulkSnapshot, at T: Double, calm: Bool) -> Bool {
        set(snap.micMuted, at: T, animated: !calm)
    }

    /// Превью «Микрофон выключен»: застегнуть с нуля. Остальные превью — без молнии.
    @discardableResult
    mutating func preview(_ m: BulkMood, at T: Double, calm: Bool) -> Bool {
        seen = true
        set(false, at: T, animated: false)
        return m == .micOff ? set(true, at: T, animated: !calm) : false
    }

    mutating func step(_ T: Double) {
        guard value != to else { return }
        let u = min(1, max(0, (T - t0) / Self.length))
        let e = u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2
        value = u >= 1 ? to : from + (to - from) * CGFloat(e)
    }
}

/// Общий вход для любого маскота: остров кормит его снимками, вид шагает его часы.
protocol MascotBrain: AnyObject {
    var manual: BulkMood? { get set }
    var mirrored: Bool { get set }
    var calm: Bool { get set }
    var amp: CGFloat { get set }
    var edge: CGFloat { get set }
    var timerProgress: (() -> Double?)? { get set }
    var downloadProgress: (() -> Double?)? { get set }
    func observe(_ snap: BulkSnapshot)
    func preview(_ m: BulkMood)
    /// Настройки поменялись — перерисовать без ожидания следующего события покоя.
    func nudge()
}

/// Покой без движения: кадр нужен только к ближайшему событию. Ступени, чтобы частота
/// не менялась каждый кадр; текущая держится, пока успевает к событию.
func mascotRestInterval(current: Double, untilEvent r: Double) -> Double {
    let fit = [3.0, 2, 1, 0.5].first { $0 <= r + 0.05 } ?? 0.25
    if current >= 0.25, current <= r + 0.05, fit <= current { return current }
    return fit
}

/// Мозг Булька: одна пружина на канал, сценарные «удары» в очереди по тем же часам, что двигают пружины.
/// Шагается из `TimelineView` вида; неявных анимаций SwiftUI на персонаже нет.
@Observable final class BulkBrain: MascotBrain {
    nonisolated deinit {}
    /// Интервал кадров: 1/60 — реакция и настоящее движение, 1/30 — ровные петли (музыка, раздумье, сон),
    /// 0,25 — покой. Вид меняет частоту по нему.
    private(set) var interval: Double = 1.0 / 60
    /// Спрятан и прозрачность дошла до нуля: холст пуст, кадры можно не считать.
    private(set) var vanished = false

    // MARK: Пружины

    struct Spring {
        var v: CGFloat
        var t: CGFloat
        var vel: CGFloat = 0
        let k: CGFloat
        let d: CGFloat
        init(_ v: CGFloat, _ k: CGFloat, _ d: CGFloat) { self.v = v; self.t = v; self.k = k; self.d = d }
        mutating func step(_ h: CGFloat, calm: Bool) {
            let dd = calm ? 2 * sqrt(k) : d
            let a = -k * (v - t) - dd * vel
            vel += a * h
            v += vel * h
        }
        mutating func snap(_ x: CGFloat) { v = x; t = x; vel = 0 }
        var settled: Bool { abs(v - t) < 0.003 && abs(vel) < 0.02 }
    }

    struct Rig {
        var x = Spring(0, 170, 14), y = Spring(0, 170, 15), s = Spring(1, 150, 17)
        var sx = Spring(1, 260, 10), sy = Spring(1, 260, 10), tilt = Spring(0, 150, 11)
        var open = Spring(1, 700, 32), oL = Spring(1, 520, 24), oR = Spring(1, 520, 24)
        var lx = Spring(0, 130, 16), ly = Spring(0, 130, 16)
        var pL = Spring(0, 210, 14), pR = Spring(0, 210, 14), aL = Spring(-20, 170, 13), aR = Spring(-20, 170, 13)
        var blush = Spring(0, 90, 18), glow = Spring(0.55, 90, 18), lid = Spring(0, 220, 22), lt = Spring(0, 170, 18)
        var op = Spring(1, 320, 36), star = Spring(0, 160, 14), level = Spring(0, 60, 16), ph = Spring(0, 190, 15)

        static let all: [WritableKeyPath<Rig, Spring>] = [\.x, \.y, \.s, \.sx, \.sy, \.tilt, \.open, \.oL, \.oR, \.lx, \.ly,
                                                         \.pL, \.pR, \.aL, \.aR, \.blush, \.glow, \.lid, \.lt, \.op, \.star, \.level, \.ph]
    }

    @ObservationIgnored var S = Rig()

    // MARK: Состояние

    enum Mode { case bead, drop }

    @ObservationIgnored private(set) var mood: BulkMood = .idle
    @ObservationIgnored private var base: BulkMood = .idle
    @ObservationIgnored private var reactionEnd: Double?
    @ObservationIgnored private var mode: Mode = .bead
    @ObservationIgnored private var place: BulkPlace = .wing
    @ObservationIgnored var eye: BulkEye = .open
    @ObservationIgnored var accent: BulkAccent = .eye
    @ObservationIgnored var mouth: BulkMouth = .none
    @ObservationIgnored private var openBase: CGFloat = 1
    @ObservationIgnored private var blinkOK = true
    @ObservationIgnored private var eq = false
    @ObservationIgnored private var orbit: CGFloat?
    @ObservationIgnored private var ring: CGFloat = -1
    @ObservationIgnored private var ringAccent: BulkAccent = .amber
    @ObservationIgnored private var gulp: CGFloat = -1
    @ObservationIgnored private var jx: CGFloat = 0
    @ObservationIgnored private var jt: CGFloat = 0
    @ObservationIgnored private var shake = false
    @ObservationIgnored private var stamp: Double = 0
    @ObservationIgnored private var flags: [String: Double] = [:]
    /// Молния на рту (микрофон выключен).
    @ObservationIgnored private(set) var zip = MicZip()

    /// Расстояние от центра бусины в крыле до нижнего края острова, pt.
    @ObservationIgnored var edge: CGFloat = 16
    /// Сдвиг к краю выреза камеры (подглядывание, сон), pt — отрицательный, к центру острова.
    @ObservationIgnored var peekX: CGFloat = -14
    /// Мышь относительно бусины (pt), когда курсор над островом.
    @ObservationIgnored var mouse: CGPoint?

    /// Маскот слева от выреза: всё зеркально (подглядывание — вправо, к камере; жесты — к крылу напротив).
    @ObservationIgnored var mirrored = false
    /// Спокойный режим («Уменьшить движение»): только глаза, веки и ореол.
    @ObservationIgnored var calm = false
    /// Сила реакций: 0,25 — тихо, 1 — обычно, 1,3 — живо.
    @ObservationIgnored var amp: CGFloat = 1
    /// Живые уровни звука (левый, правый) для глаз-эквалайзера; nil — имитация.
    @ObservationIgnored var audio: (() -> (CGFloat, CGFloat)?)?
    /// Сколько прошло таймера (0…1) и сколько скачано (0…1) — читаются каждый кадр.
    @ObservationIgnored var timerProgress: (() -> Double?)?
    @ObservationIgnored var downloadProgress: (() -> Double?)?
    /// Долго без дела и ночь — проверяются раз в несколько секунд.
    @ObservationIgnored private var ambientAt: Double = 0
    @ObservationIgnored private var away = false

    // MARK: Часы и очередь

    @ObservationIgnored private var T: Double = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var tt: Double = 0
    @ObservationIgnored private var token = 0
    private struct Beat { let t: Double; let tok: Int?; let fn: (BulkBrain) -> Void }
    @ObservationIgnored private var queue: [Beat] = []
    @ObservationIgnored private var blinkT: Double = 2
    @ObservationIgnored private var lastSnap = BulkSnapshot()
    @ObservationIgnored private var nextIdleDrop: Double = 70
    /// До какого времени идёт сценка покоя (её движение — на 60 кадрах).
    @ObservationIgnored private var beatsUntil: Double = 0
    /// Потолок шага часов: в покое кадры редкие, и шаг должен покрывать весь промежуток.
    @ObservationIgnored private var restCap: Double = 1
    @ObservationIgnored private(set) var fx = BulkFX()
    /// Превью в настройках: состояние выбрано вручную, остров не читается.
    @ObservationIgnored var manual: BulkMood?

    init() {
        S.x.snap(0); S.y.snap(0)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.react(.wake) }
        }
    }

    private func at(_ sec: Double, _ fn: @escaping (BulkBrain) -> Void) { queue.append(Beat(t: T + sec, tok: token, fn: fn)) }
    private func atG(_ sec: Double, _ fn: @escaping (BulkBrain) -> Void) { queue.append(Beat(t: T + sec, tok: nil, fn: fn)) }

    private func runQueue() {
        var i = 0
        while i < queue.count {
            let q = queue[i]
            if q.t <= T {
                queue.remove(at: i)
                if q.tok == nil || q.tok == token { q.fn(self) }
            } else { i += 1 }
        }
    }

    private func every(_ key: String, _ period: Double, _ fn: (Int) -> Void) {
        let n = Double(Int(tt / period))
        if flags[key] != n { flags[key] = n; fn(Int(n)) }
    }

    private func kick(_ k: WritableKeyPath<Rig, Spring>, _ v: CGFloat) { if !calm { S[keyPath: k].vel += v * amp } }

    // MARK: Входы

    /// Новые данные острова: фон, место, события.
    func observe(_ snap: BulkSnapshot) {
        guard manual == nil else { return }
        let old = lastSnap
        lastSnap = snap
        if snap.place != place { setPlace(snap.place) }
        base = snap.base == .idle && away ? .away : snap.base
        if zip.follow(snap, at: T, calm: calm) { zipNod() }
        if let e = BulkSnapshot.event(from: old, to: snap, idle: mood == .idle || mood == .micOff) { react(e) }
        if reactionEnd == nil, mood != base { enter(base) }
        interval = 1.0 / 60
    }

    /// Застегнул рот — довольный кивок (бегунок доехал).
    private func zipNod() {
        guard !calm else { return }
        atG(MicZip.length + 0.02) { b in b.kick(\.y, 26); b.S.ly.t = 0.45 }
        atG(MicZip.length + 0.36) { b in b.S.ly.t = b.mood == .micOff ? 0.15 : 0 }
    }

    /// Вызывается из обновления острова — частоту меняем не посреди него.
    func nudge() { DispatchQueue.main.async { [weak self] in if let self, self.interval > 0.25 { self.interval = 0.25 } } }

    /// Короткая реакция; фон вернётся сам.
    func react(_ m: BulkMood) {
        // Срочное «агент ждёт» не перебивается мелочами.
        if mood == .wait, m.duration != nil, m != .agentDone { return }
        enter(m)
        interval = 1.0 / 60
    }

    /// Превью: показать состояние вручную (и держать фоновое).
    func preview(_ m: BulkMood) {
        manual = m
        setPlace(.wing)
        enter(m)
        if zip.preview(m, at: T, calm: calm) { zipNod() }
        interval = 1.0 / 60
    }

    private func setPlace(_ p: BulkPlace) {
        let was = place
        place = p
        if p != .hidden { vanished = false }
        switch p {
        case .hidden, .open:
            S.op.t = 0
        case .under:
            S.op.t = 1
            if was == .hidden { S.op.snap(1) }
            _ = toDrop(12)
        case .wing, .shelf:
            if was == .hidden {
                snapBead()
                S.op.snap(0); S.op.t = 1
                S.sy.snap(0.5); S.sx.snap(1.3); S.sy.t = 1; S.sx.t = 1
            } else if mode == .drop {
                toBead(force: true)
            }
            S.op.t = 1
        }
    }

    // MARK: Капля и бусина

    @discardableResult
    private func toDrop(_ depth: CGFloat) -> Bool {
        // В полке края острова рядом нет — каплей не свисаем.
        if place == .shelf { return false }
        if calm, place != .under { pulse(2); return false }
        if mode == .drop { S.y.t = edge + depth; return true }
        S.sy.t = 0.55; S.sx.t = 1.22; S.open.t = 0.15; S.y.t = 3
        at(0.15) { b in
            b.mode = .drop
            b.S.x.snap(0); b.S.y.snap(b.edge - 4); b.S.sy.snap(0.8); b.S.sx.snap(1.1); b.S.tilt.snap(0)
            b.S.sy.t = 1; b.S.sx.t = 1; b.S.y.t = b.edge + depth; b.S.open.t = b.openBase
        }
        return true
    }

    private func toBead(force: Bool = false) {
        guard mode == .drop, force || place != .under else { return }
        S.y.t = edge - 5; S.sy.t = 1.18; S.sx.t = 0.84; S.open.t = 0.25
        atG(0.22) { b in
            guard b.mode == .drop, b.place != .under else { return }
            b.mode = .bead
            b.S.x.snap(0); b.S.y.snap(4); b.S.sy.snap(0.4); b.S.sx.snap(1.28)
            b.S.y.t = 0; b.S.sy.t = 1; b.S.sx.t = 1; b.S.open.t = b.openBase
        }
    }

    private func snapBead() {
        mode = .bead
        S.x.snap(0); S.y.snap(0); S.sx.snap(1); S.sy.snap(1); S.tilt.snap(0)
    }

    private func home() { S.x.t = 0; if mode == .bead { S.y.t = 0 } }

    private func pulse(_ n: Int) {
        let g0 = S.glow.t
        for i in 0..<n {
            at(Double(i) * 0.7) { $0.S.glow.t = 1.15 }
            at(Double(i) * 0.7 + 0.35) { $0.S.glow.t = g0 }
        }
    }

    private func lookMouse() -> Bool {
        guard let m = mouse else { return false }
        S.lx.t = BulkGeometry.clamp((m.x - S.x.v) / 90, -1, 1)
        S.ly.t = BulkGeometry.clamp((m.y - S.y.v) / 50, -1, 1)
        return true
    }

    // MARK: Вход в состояние

    @ObservationIgnored private let log = Log.logger("Bulk")

    private func enter(_ m: BulkMood) {
        log.debug("enter \(m.rawValue, privacy: .public) base=\(self.base.rawValue, privacy: .public) T=\(self.T)")
        token += 1
        mood = m
        tt = 0
        flags = [:]
        reactionEnd = m.duration.map { T + $0 * (calm ? 0.8 : 1) }
        eye = .open; accent = .eye; mouth = .none; openBase = 1; blinkOK = true; eq = false; orbit = nil
        ringAccent = .amber; gulp = -1; shake = false
        S.open.t = 1; S.glow.t = 0.55; S.lid.t = 0; S.lt.t = 0; S.pL.t = 0; S.pR.t = 0; S.aL.t = -20; S.aR.t = -20
        S.oL.t = 1; S.oR.t = 1; S.blush.t = 0; S.tilt.t = 0; S.lx.t = 0; S.ly.t = 0; S.sx.t = 1; S.sy.t = 1; S.ph.t = 0
        if place != .hidden { S.op.t = 1 }
        if mode == .bead { S.x.t = 0; S.y.t = 0 }
        fx.clearLoops()
        stamp = T
        switch m {
        case .idle:
            toBead()
        case .hover:
            toBead()
            S.sy.t = 0.7; S.sx.t = 1.2; S.open.t = 0.6
            at(0.14) { b in
                b.S.sy.t = 1.1; b.S.sx.t = 0.93; b.S.y.t = -1.5; b.kick(\.sy, 3); b.S.open.t = 1
                b.eye = .wide; b.S.glow.t = 0.95; b.S.blush.t = 0.5; b.S.pR.t = 0.85
            }
            at(0.45) { b in b.S.sy.t = 1.03; b.S.sx.t = 0.99 }
            at(1.32) { b in b.S.pR.t = 0; b.S.aR.t = -20 }
            at(1.6) { b in b.S.y.t = 0; b.S.sy.t = 1; b.S.sx.t = 1; b.eye = .open; b.S.glow.t = 0.7; b.S.blush.t = 0 }
        case .music:
            toBead()
            accent = .mint; S.glow.t = 0.8; eq = !calm; eye = calm ? .happy : .open; blinkOK = false
            fx.loop(.notes)
        case .pause:
            // Замирает посреди движения, глаза открываются: «ну?»
            accent = .mint; eye = .wide; S.glow.t = 0.6; S.tilt.t = 4; S.ly.t = -0.3
            at(0.9) { b in b.eye = .open; b.S.tilt.t = 0 }
        case .next:
            accent = .mint; S.lx.t = 1; S.sx.t = 1.18; S.sy.t = 0.9; S.x.t = mode == .bead ? 3 : 0
            at(0.25) { b in b.S.sx.t = 0.94; b.S.sy.t = 1.06; b.home() }
            at(0.55) { b in b.S.sx.t = 1; b.S.sy.t = 1; b.S.lx.t = 0 }
        case .timer:
            toBead()
            accent = .amber; S.glow.t = 0.45; S.lid.t = 0.38; S.lt.t = 9; S.ly.t = 0.35
        case .breakTime:
            // Перерыв: потягивается двумя ложноножками, глаза-дуги.
            accent = .mint; eye = .closed
            S.sy.t = 1.22; S.sx.t = 0.86; S.pL.t = 1; S.pR.t = 1; S.aL.t = -82; S.aR.t = -82; S.y.t = mode == .bead ? -1.5 : S.y.t
            at(0.9) { b in b.S.sy.t = 0.86; b.S.sx.t = 1.12; b.S.pL.t = 0; b.S.pR.t = 0; b.home() }
            at(1.2) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.eye = .happy; b.S.glow.t = 0.85; b.kick(\.sy, 3) }
            at(2.2) { b in b.eye = .open; b.S.glow.t = 0.55 }
        case .timeUp:
            accent = .amber; S.glow.t = 1; ringAccent = .amber
            if toDrop(17) {
                at(0.16) { b in
                    b.eye = .wide; b.S.pL.t = 0.8; b.S.pR.t = 0.8; b.S.aL.t = -70; b.S.aR.t = -70; b.kick(\.sy, 5)
                    b.shake = true; b.fx.loop(.rays)
                }
                at(1.85) { b in b.shake = false; b.fx.clearLoops(); b.S.pL.t = 0; b.S.pR.t = 0; b.eye = .open }
                at(1.9) { b in b.toBead() }
            } else { eye = .wide; pulse(3) }
        case .meet:
            // Встреча скоро: показывает ложноножкой на событие, янтарный пульс.
            toBead()
            accent = .amber; eye = .wide; S.glow.t = 0.9
            S.pL.t = 0.9; S.aL.t = -6; S.lx.t = -1; S.tilt.t = -5
            pulse(2)
            at(1.9) { b in b.S.pL.t = 0; b.S.tilt.t = 0; b.eye = .open; b.S.lx.t = 0 }
        case .think:
            toBead()
            eye = .dot; accent = .violet; S.glow.t = 0.95; blinkOK = false
            if calm { eq = true } else { orbit = 0 }
            fx.loop(.bubbles)
        case .wait:
            eye = .wide; accent = .coral; S.glow.t = 1
            if toDrop(19) { at(0.2) { b in b.S.pR.t = 1 } }
            fx.loop(.excl); fx.loop(.sweat)
        case .agentDone:
            toBead()
            eye = .star; accent = .mint; S.glow.t = 1; S.blush.t = 0.5
            S.sy.t = 0.72; S.sx.t = 1.2
            at(0.13) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.kick(\.sy, 5); b.kick(\.y, -60); b.S.star.t = 1 }
            at(0.8) { b in b.S.star.t = 0 }
            at(2.0) { b in b.eye = .open; b.S.glow.t = 0.6; b.S.blush.t = 0 }
        case .download:
            toBead()
            S.ly.t = 0.6
        case .downloadDone:
            toBead()
            S.sy.t = 0.72; S.sx.t = 1.2
            at(0.14) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.kick(\.sy, 5); b.kick(\.y, -60)
                b.eye = .happy; b.accent = .mint; b.S.glow.t = 1; b.S.blush.t = 0.5; b.S.star.t = 1
            }
            at(0.9) { b in b.S.star.t = 0 }
            at(1.9) { b in b.eye = .open; b.S.glow.t = 0.6; b.S.blush.t = 0 }
        case .drag:
            // Файл тянут к острову: глаза следят, тело тянется к нему.
            toBead()
            eye = .wide; S.lx.t = 0.5; S.ly.t = 1; S.sy.t = 1.12; S.sx.t = 0.92; S.y.t = mode == .bead ? 1.5 : S.y.t
            if place == .shelf {
                // В полке файл слева — туда и тянется.
                S.lx.t = -0.8; S.ly.t = 0.5; S.pL.t = 0.55; S.aL.t = 30
            } else {
                S.pR.t = 0.5; S.aR.t = 50
            }
        case .shelf where place == .shelf:
            // В полке: ложноножка подхватывает файл слева, Бульк его проглатывает.
            eye = .wide; S.lx.t = -0.9; S.ly.t = 0.4
            if calm { pulse(1); eye = .happy; accent = .mint; break }
            fx.shot(.fileGrab, at: T)
            S.pL.t = 0.95; S.aL.t = 22; S.tilt.t = -6
            at(0.55) { b in b.S.pL.t = 0.4; b.S.aL.t = -5; b.S.sx.t = 1.14; b.S.sy.t = 0.9; b.S.lx.t = -0.3 }
            at(0.85) { b in
                b.S.pL.t = 0; b.S.sx.t = 0.88; b.S.sy.t = 1.16; b.S.tilt.t = 0; b.kick(\.sy, 3)
                b.eye = .happy; b.S.lx.t = 0; b.S.ly.t = 0
            }
            at(1.2) { b in b.S.sx.t = 1; b.S.sy.t = 1; b.accent = .mint; b.S.glow.t = 0.9; b.S.blush.t = 0.45 }
            at(2.3) { b in b.eye = .open; b.S.blush.t = 0; b.S.glow.t = 0.55; b.accent = .eye }
        case .shelf:
            eye = .wide; S.lx.t = 0.3; S.ly.t = 0.9
            if calm { pulse(1); eye = .happy; accent = .mint; break }
            fx.shot(.fileIn, at: T)
            at(0.2) { b in _ = b.toDrop(15) }
            at(0.42) { b in b.S.sx.t = 1.2; b.S.sy.t = 0.94; b.S.pL.t = 0.85; b.S.pR.t = 0.85; b.S.aL.t = 42; b.S.aR.t = 42 }
            at(1.0) { b in
                b.S.sy.t = 0.8; b.S.sx.t = 1.24; b.kick(\.sy, -3); b.S.aL.t = 78; b.S.aR.t = 78; b.S.pL.t = 0.45; b.S.pR.t = 0.45
                b.eye = .happy; b.S.lx.t = 0; b.S.ly.t = 0
            }
            at(1.12) { b in b.S.pL.t = 0; b.S.pR.t = 0; b.S.sx.t = 0.88; b.S.sy.t = 1.16; b.flags["gulp"] = b.tt }
            at(1.55) { b in b.gulp = -1; b.flags["gulp"] = nil; b.toBead() }
            at(1.9) { b in b.eye = .happy; b.accent = .mint; b.S.glow.t = 0.9; b.S.blush.t = 0.45 }
            at(2.5) { b in b.eye = .open; b.S.blush.t = 0; b.S.glow.t = 0.55; b.accent = .eye }
        case .charge:
            toBead()
            eye = .wide; S.glow.t = 1; accent = .mint; shake = true
            at(0.32) { b in
                b.shake = false; b.S.sy.t = 1.2; b.S.sx.t = 0.86; b.S.y.t = b.mode == .bead ? -1 : b.S.y.t; b.eye = .happy
                if !b.calm { b.fx.shot(.ripple, at: b.T) }
                b.fx.shot(.sparks, at: b.T)
            }
            at(1.4) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.home() }
            at(2.2) { b in b.eye = .open }
        case .low20:
            // Сонный вздох: веки тяжелеют.
            toBead()
            accent = .coral; S.glow.t = 0.4; S.lid.t = 0.45; S.lt.t = -10; S.ly.t = 0.4; openBase = 0.95
            S.sy.t = 0.88; S.sx.t = 1.1
            at(0.9) { b in b.S.sy.t = 1; b.S.sx.t = 1 }
            at(2.0) { b in b.S.lid.t = 0.2 }
        case .low:
            accent = .coral; S.glow.t = 0.45; S.lid.t = 0.5; S.lt.t = -12; S.ly.t = 0.45; openBase = 0.95
            if toDrop(15) {
                at(0.3) { b in b.S.pL.t = 0.45; b.S.pR.t = 0.45; b.S.aL.t = 75; b.S.aR.t = 75; b.S.sy.t = 1.14; b.S.sx.t = 0.9 }
                at(1.05) { b in b.fx.shot(.fallDrop, at: b.T); b.kick(\.sy, -2) }
                at(1.6) { b in b.S.pL.t = 0; b.S.pR.t = 0 }
                at(1.75) { b in b.toBead() }
            }
        case .full:
            // Гордость: «подбородок» вверх, глаза-дуги, серп-звезда.
            toBead()
            eye = .happy; accent = .mint; S.glow.t = 0.95; S.ly.t = -0.7; S.tilt.t = -3
            S.sy.t = 1.12; S.sx.t = 0.92
            at(0.2) { b in b.S.star.t = 1; b.kick(\.sy, 3) }
            at(1.0) { b in b.S.star.t = 0 }
            at(1.6) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.S.ly.t = 0; b.S.tilt.t = 0; b.eye = .open }
        case .awake:
            // Не давать спать: глаза распахнуты, держит кружку, пару секунд не моргает.
            toBead()
            eye = .wide; accent = .amber; S.glow.t = 0.85; blinkOK = false
            S.pL.t = 0.7; S.pR.t = 0.7; S.aL.t = -35; S.aR.t = -35; S.ly.t = -0.3
            fx.loop(.mug)
            at(2.1) { b in b.S.pL.t = 0; b.S.pR.t = 0; b.fx.clearLoops(); b.eye = .open }
        case .notif:
            toBead()
            S.sy.t = 0.72; S.sx.t = 1.2
            at(0.11) { b in b.S.sy.t = 1.12; b.S.sx.t = 0.92; b.S.y.t = b.mode == .bead ? -2 : b.S.y.t; b.eye = .wide; b.S.glow.t = 0.9; b.kick(\.sy, 3) }
            at(0.42) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.home(); b.S.lx.t = -1; b.S.ly.t = 0.1
                b.S.pL.t = 0.9; b.S.aL.t = -4; b.S.tilt.t = -6
            }
            at(2.1) { b in b.S.pL.t = 0; b.S.tilt.t = 0; b.eye = .open; b.S.lx.t = -0.3; b.S.glow.t = 0.55 }
        case .nod:
            // Мелкое «готово»: короткий кивок, глаза-дуги.
            eye = .happy; S.glow.t = 0.75
            kick(\.y, 30); S.ly.t = 0.5
            at(0.35) { b in b.S.ly.t = 0 }
            at(0.9) { b in b.eye = .open; b.S.glow.t = 0.55 }
        case .volume:
            // Громкость и яркость: глаза ходят вслед за уровнем, на нуле зажмуривается.
            let v = CGFloat(lastSnap.volume ?? 0.5)
            S.ly.t = 0.9 - 1.8 * v
            if v <= 0.001 { eye = .closed } else { S.open.t = 0.7 + 0.5 * v; S.glow.t = 0.45 + 0.45 * v }
        case .pods:
            // Наушники: опускаются сверху и надеваются, Бульк довольно жмурится и покачивается; в конце снимает.
            toBead()
            accent = .mint; S.glow.t = 0.75; eye = .wide; S.ly.t = -0.7
            at(0.12) { $0.S.ph.t = 1 }
            at(0.42) { b in b.S.sy.t = 0.86; b.S.sx.t = 1.12; b.kick(\.sy, -2); b.eye = .happy; b.S.ly.t = 0; b.S.glow.t = 0.9 }
            at(0.7) { b in b.S.sy.t = 1; b.S.sx.t = 1 }
            at(2.35) { b in b.S.ph.t = 0; b.eye = .open; b.S.tilt.t = 0 }
        case .night:
            toBead()
            S.x.t = peekX + 2; eye = .closed; accent = .night; S.glow.t = 0.25; S.tilt.t = -5; S.y.t = 1; blinkOK = false
            fx.loop(.zzz)
        case .wake:
            toBead()
            eye = .closed; accent = .night; blinkOK = false; S.glow.snap(0.3)
            if !calm { S.x.snap(peekX + 2); S.sy.snap(0.86); S.sx.snap(1.1); S.tilt.snap(-5); S.y.snap(1)
                S.x.t = peekX + 2; S.sy.t = 0.86; S.sx.t = 1.1; S.tilt.t = -5; S.y.t = 1 }
            S.glow.t = 0.3
            at(0.35) { b in b.eye = .open; b.S.open.snap(0.2); b.S.open.t = 0.3 }
            at(0.5) { b in b.S.open.t = 0.05 }
            at(0.7) { b in b.S.open.t = 0.65; b.S.tilt.t = 0; b.home(); b.accent = .eye; b.S.glow.t = 0.5; b.S.sy.t = 1; b.S.sx.t = 1 }
            at(1.05) { b in b.eye = .closed; b.S.sy.t = 1.24; b.S.sx.t = 0.86; b.S.pL.t = 1; b.S.pR.t = 1; b.S.aL.t = -82; b.S.aR.t = -82; b.S.y.t = -1.5 }
            at(1.6) { b in b.S.sy.t = 0.82; b.S.sx.t = 1.15; b.S.pL.t = 0; b.S.pR.t = 0; b.S.y.t = 0 }
            at(1.78) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.flags["shake"] = b.tt; if !b.calm { b.fx.shot(.splash, at: b.T) } }
            at(2.25) { b in b.eye = .happy; b.S.glow.t = 0.85; b.S.open.t = 1; b.openBase = 1; b.kick(\.sy, 4) }
            at(2.55) { b in b.eye = .open; b.blinkOK = true; b.S.lx.t = -0.8 }
            at(2.8) { b in b.S.lx.t = 0.8 }
            at(3.0) { b in b.S.lx.t = 0; b.S.glow.t = 0.55 }
        case .away:
            // Долго без дела: тает шире и ниже, веки тяжелеют.
            toBead()
            S.sy.t = 0.78; S.sx.t = 1.18; S.y.t = 1.5; S.lid.t = 0.42; S.lt.t = -4; S.glow.t = 0.35; openBase = 0.85
        case .micOff:
            // Микрофон выключен: рот на молнии, веки чуть опущены, ореол спокойный.
            toBead()
            S.lid.t = 0.3; S.lt.t = 0; S.glow.t = 0.45; S.ly.t = 0.15; openBase = 0.92
        case .error:
            toBead()
            eye = .x; accent = .coral; S.glow.t = 0.95; kick(\.sy, -3.5)
            at(0.6) { b in
                b.eye = .open; b.S.lid.t = 0.36; b.S.lt.t = -16; b.S.sy.t = 0.9; b.S.sx.t = 1.06; b.S.y.t = 1; b.S.glow.t = 0.55; b.S.ly.t = 0.45
                b.fx.shot(.tear, at: b.T)
            }
            at(2.7) { b in b.S.sy.t = 0.82; b.S.sx.t = 1.14 }
            at(3.0) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.accent = .eye; b.S.lid.t = 0.1; b.S.lt.t = -6; b.S.ly.t = 0; b.S.y.t = 0 }
        }
        if place == .under, mode == .bead { _ = toDrop(12) }
    }

    // MARK: Кадр

    /// Сдвигает часы на `date`, шагает пружины. Индикаторы (кольцо, уровень) — из последнего снимка.
    func step(to date: Date) {
        // Часы идут по настоящему времени (до 1 с за кадр — после паузы не прыгаем далеко);
        // пружины шагают мелкими подшагами ниже.
        // В покое кадры редкие (до 3 с) — потолок шага не меньше заказанного промежутка.
        let dt: Double = last.map { min(max(1, restCap), max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        T += dt
        tt += dt
        jx = 0; jt = 0
        runQueue()
        zip.step(T)
        // Реакция кончилась — назад в фон.
        if let end = reactionEnd, T >= end {
            reactionEnd = nil
            if let m = manual { if m.duration != nil { enter(m) } } else { enter(base) }
        }
        tick()
        blink(dt)
        idleBeats()
        if calm {
            if mode == .bead { S.x.t = place == .wing ? S.x.t : 0 }
            S.sx.t = 1; S.sy.t = 1; S.tilt.t = 0; S.pL.t = 0; S.pR.t = 0
        }
        let snap = lastSnap
        // Встроенные индикаторы.
        if manual == nil, let p = timerProgress?() {
            ring = CGFloat(max(0, 1 - p))
        } else if manual == .timer {
            ring = CGFloat(0.97 - (tt / 40).truncatingRemainder(dividingBy: 0.9))
        } else { ring = -1 }
        if snap.timerFinished { ring = 1 }
        if manual == .download {
            S.level.t = CGFloat((tt / 3).truncatingRemainder(dividingBy: 1))
        } else if manual == nil, snap.downloading {
            // Шаг в 1 %: мелкие сдвиги прогресса не будят пружину каждый кадр.
            S.level.t = CGFloat(((downloadProgress?() ?? 0.3) * 100).rounded() / 100)
        } else { S.level.t = 0 }
        let n = max(1, Int((dt * 240).rounded(.up)))
        let h = CGFloat(dt) / CGFloat(n)
        for _ in 0..<n { for k in Rig.all { S[keyPath: k].step(h, calm: calm) } }
        fx.prune(now: T)
        ambient()
        let springsSettled = Rig.all.allSatisfy { S[keyPath: $0].settled }
        // Уровень загрузки двигается только пока не осела его пружина — это уже в springsSettled.
        let busy = reactionEnd != nil || !queue.isEmpty || !springsSettled || eq || orbit != nil || shake
            || fx.hasLoops || fx.hasShots || mood == .wait || mouse != nil || zip.moving
        // Настоящее движение — 60 к/с; ровные петли (биты музыки, раздумье с кружащим взглядом, ожидание, сон,
        // таймер, загрузка) глаз на 30 не отличит.
        let lively60 = reactionEnd != nil || !queue.isEmpty || shake || fx.hasShots || mouse != nil || zip.moving
        let rhythmOnly = busy && !lively60 && (mood == .music || mood == .think || mood == .wait || mood == .night
            || mood == .timer || mood == .download)
        // Моргание в покое — короткое движение век: 30 кадров хватает, 60 оставляем сценкам.
        // Только веки: кроме пружины `open` всё осело, в очереди — только глобальные шаги моргания.
        let openKey: WritableKeyPath<Rig, Spring> = \.open
        let lidsOnly = Rig.all.allSatisfy { $0 == openKey || S[keyPath: $0].settled }
        let blinkOnly = busy && lidsOnly && reactionEnd == nil && !queue.contains { $0.tok != nil } && orbit == nil && !eq
            && tt > 1.2 && T >= beatsUntil && !fx.hasShots && !fx.hasLoops && !zip.moving
            && mouse == nil && !shake && (mood == .idle || mood == .away || mood == .micOff)
        // Сон ночью и раздумье или ожидание, пока никого нет, — медленные петли: 12–15 кадров.
        let slow = rhythmOnly && reactionEnd == nil && queue.isEmpty
            && (mood == .night || (away && (mood == .think || mood == .wait)))
        var want: Double = !busy ? 0.25 : slow ? (mood == .night ? 1.0 / 12 : 1.0 / 15) : rhythmOnly || blinkOnly ? 1.0 / 30 : 1.0 / 60
        // Покой без движения: кадр нужен только к ближайшему событию (моргание, сценка, проверка фона).
        if !busy, manual == nil, place != .hidden, ring < 0, !snap.downloading,
           mood == .idle || mood == .away || mood == .micOff {
            var next = min(blinkT, ambientAt - T)
            if mood == .idle, place == .wing { next = min(next, nextIdleDrop - T) }
            want = mascotRestInterval(current: interval, untilEvent: next)
        }
        let wantI = want
        restCap = want * 1.5
        // Меняем частоту кадров не посреди отрисовки.
        if interval != wantI { DispatchQueue.main.async { [weak self] in if self?.interval != wantI { self?.interval = wantI } } }
        let gone = place == .hidden && S.op.t < 0.01 && S.op.v < 0.01
        if vanished != gone { DispatchQueue.main.async { [weak self] in if self?.vanished != gone { self?.vanished = gone } } }
    }

    /// Фон в покое: долго без дела — тает; поздно ночью — спит у края выреза.
    private func ambient() {
        guard manual == nil, T >= ambientAt else { return }
        ambientAt = T + 3
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if away, idle < 2 {
            away = false
            if base == .away { base = .idle; react(.wake) }
        } else if !away, idle > 300 {
            away = true
        }
        guard lastSnap.base == .idle else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let want: BulkMood = away ? .away : (hour < 6 ? .night : .idle)
        if base != want {
            base = want
            if reactionEnd == nil { enter(want) }
        }
    }

    private func tick() {
        switch mood {
        case .idle:
            if !lookMouse() { S.lx.t = 0; S.ly.t = 0 }
        case .hover:
            if !lookMouse() { S.lx.t = 0.15; S.ly.t = -0.6 }
            if tt > 0.15, tt < 1.3 { S.aR.t = -62 + CGFloat(sin((tt - 0.15) * 11)) * 26 }
        case .pods:
            // Слушает: медленно покачивается в наушниках.
            if tt > 0.8, tt < 2.3, !calm { S.tilt.t = CGFloat(sin((tt - 0.8) * 3.4)) * 5 }
        case .music:
            let ampl: CGFloat = 1
            let (L, R) = levels()
            every("b", 0.5) { n in
                kick(\.sy, -4.2 * ampl); kick(\.sx, 2.4 * ampl)
                let d: CGFloat = n % 2 == 1 ? 1 : -1
                S.tilt.t = d * 6 * ampl
                S.lx.t = d * 0.22
            }
            if eq, mood == .music { S.oL.t = 0.3 + L; S.oR.t = 0.3 + R }
            S.glow.t = calm ? 0.55 + 0.25 * (L + R) / 2 : 0.5 + 0.45 * (L + R) / 2
        case .timer:
            if lastSnap.musicPlaying {
                let (L, R) = levels()
                eq = !calm
                if eq { S.oL.t = 0.3 + L; S.oR.t = 0.3 + R }
            } else { eq = false }
            every("n", 4.2) { n in
                if n > 0 { kick(\.y, 24); S.ly.t = 0.65; at(0.45) { $0.S.ly.t = 0.35 } }
            }
            if lastSnap.timerFinished { S.glow.t = 0.45 + 0.3 * CGFloat(sin(tt * 3)) }
        case .timeUp:
            if shake {
                if tt.truncatingRemainder(dividingBy: 1) < 0.62 { jx = CGFloat(sin(tt * 70)) * 1.5 }
                S.aL.t = -70 + CGFloat(sin(tt * 16)) * 22
                S.aR.t = -70 - CGFloat(sin(tt * 16)) * 22
            }
        case .think:
            if calm {
                let a = Int(tt / 0.7) % 2
                S.oL.t = a == 1 ? 0.55 : 1; S.oR.t = a == 1 ? 1 : 0.55
            } else {
                orbit = CGFloat(tt * 4.4)
                S.tilt.t = CGFloat(sin(tt * 1.3)) * 5
            }
        case .wait:
            if mode == .drop {
                S.aR.t = -78 + CGFloat(sin(tt * 14)) * 30
                every("h", 0.5) { n in
                    if n % 5 == 4 {
                        S.y.t = edge + 27; S.sy.t = 1.25; S.sx.t = 0.86; S.lx.t = 0; S.ly.t = -0.2
                    } else {
                        S.y.t = edge + 19; S.sy.t = 1; S.sx.t = 1; kick(\.y, -55); kick(\.sy, 3)
                        S.lx.t = n % 2 == 1 ? 0.4 : -0.4; S.ly.t = -0.6
                    }
                }
            } else { S.glow.t = 0.72 + 0.28 * CGFloat(sin(tt * 3.2)) }
        case .download:
            S.ly.t = 0.6 - S.level.v * 1.1
        case .shelf:
            if let g0 = flags["gulp"] {
                let g = min(1, (tt - g0) / 0.36)
                gulp = CGFloat(g)
                if g >= 1 { gulp = -1; flags["gulp"] = nil }
            }
        case .charge:
            if shake { jx = CGFloat(sin(tt * 95)) * 1.2 }
            if tt > 1.4 { S.glow.t = 0.6 + 0.25 * CGFloat(sin(tt * 2.6)) }
        case .low:
            if mode == .drop { S.x.t = CGFloat(sin(tt * 1.1)) * 1.5 }
            S.glow.t = 0.28 + 0.14 * CGFloat(sin(tt * 1.6))
        case .night:
            let b = CGFloat(sin(tt * 1.2))
            S.sy.t = 0.86 + 0.03 * b; S.sx.t = 1.1 - 0.025 * b
        case .wake:
            if let s0 = flags["shake"], tt - s0 < 0.5 { jt = CGFloat(sin((tt - s0) * 48) * 12 * (1 - (tt - s0) / 0.5)) }
        case .error:
            if tt < 0.45 { jx = CGFloat(sin(tt * 80) * 1.8 * (1 - tt / 0.45)) }
        case .volume:
            let v = CGFloat(lastSnap.volume ?? 0.5)
            S.ly.t = 0.9 - 1.8 * v
            eye = v <= 0.001 ? .closed : .open
        case .awake:
            if !lookMouse() { S.lx.t = 0 }
        default:
            break
        }
    }

    /// Уровни левого и правого канала: живые, если есть перехват звука, иначе ритм-имитация.
    private func levels() -> (CGFloat, CGFloat) {
        if let a = audio?() { return a }
        func lev(_ ch: Double) -> CGFloat {
            let bp = 0.5, ph = tt.truncatingRemainder(dividingBy: bp) / bp, env = exp(-ph * 3.2)
            let n = 0.5 + 0.5 * sin(tt * (7.1 + ch * 2.3) + ch * 1.7) * sin(tt * 2.9 + ch)
            return CGFloat(min(1, 0.16 + 0.6 * env + 0.3 * n))
        }
        return (lev(0), lev(1))
    }

    private func blink(_ dt: Double) {
        blinkT -= dt
        guard blinkT <= 0 else { return }
        blinkT = 2.5 + Double((Int(T * 997) % 400)) / 100
        guard blinkOK, !eq, eye == .open || eye == .wide else { return }
        S.open.t = 0.05
        atG(0.11) { $0.S.open.t = $0.openBase }
        if Int(T * 31) % 9 < 2 {
            atG(0.26) { b in b.S.open.t = 0.05; b.atG(0.1) { $0.S.open.t = $0.openBase } }
        }
    }

    /// Покой: изредка оглядывается, подглядывает у камеры и булькает вниз (не чаще раза в минуту).
    private func idleBeats() {
        guard mood == .idle, place == .wing, manual == nil || manual == .idle, mouse == nil else { return }
        let gap: Double = manual == .idle ? 9 : 70
        guard T >= nextIdleDrop else { return }
        nextIdleDrop = T + gap + Double(Int(T * 7) % 40)
        beatsUntil = T + 3
        let pick = Int(T * 13) % 3
        switch pick {
        case 0:
            // Оглядывается.
            for i in 0..<6 { at(Double(i) * 0.35) { b in b.S.lx.t = i % 2 == 0 ? 0.9 : -0.9; b.S.tilt.t = b.S.lx.t * 4 } }
            at(2.2) { b in b.S.lx.t = 0; b.S.tilt.t = 0 }
        case 1:
            // Подглядывает у края выреза: сжимается и смотрит в «объектив».
            if calm { pulse(1); return }
            S.x.t = peekX; S.tilt.t = -5; S.lx.t = -1; S.ly.t = -0.4; S.sx.t = 0.9
            at(2.7) { b in b.home(); b.S.tilt.t = 0; b.S.sx.t = 1; b.S.lx.t = 0; b.S.ly.t = 0 }
        default:
            // «Бульк» вниз и обратно.
            guard amp >= 0.5, toDrop(14) else { return }
            S.ly.t = 0.75
            for i in 0..<5 { at(0.3 + Double(i) * 0.35) { b in b.S.lx.t = i % 2 == 0 ? 0.85 : -0.85 } }
            at(2.2) { b in b.S.lx.t = 0; b.S.ly.t = 0; b.toBead() }
        }
        interval = 1.0 / 60
    }

    // MARK: Поза

    /// Поза и куда её поставить: сдвиг от дома (бусины в крыле), масштаб, наклон, прозрачность.
    struct Frame {
        var pose: BulkPose
        var offset: CGPoint
        var scale: CGFloat
        var tilt: CGFloat
        var opacity: CGFloat
    }

    func frame(pixelScale: CGFloat) -> Frame {
        let s = S.s.v, sx = S.sx.v, sy = S.sy.v
        let J: CGFloat = calm ? 0 : 1
        var x = S.x.v + jx * J, y = S.y.v
        var tilt = S.tilt.v + jt * J
        var p = BulkPose()
        if mode == .drop {
            y += (sy - 1) * BulkPose.ry * s
            p.h = 1
            p.edge = (edge - y) / s
            p.ax = -x / s
            tilt = 0
        } else {
            y += (1 - sy) * BulkPose.ry * s
        }
        p.rx = BulkPose.rx * sx
        p.ry = BulkPose.ry * sy
        p.gulp = gulp
        p.eye = eye
        p.open = S.open.v
        if eq { p.openL = S.oL.v; p.openR = S.oR.v }
        if mood == .think, calm { p.openL = S.oL.v; p.openR = S.oR.v }
        p.lookX = S.lx.v; p.lookY = S.ly.v
        p.orbit = orbit
        p.accent = accent
        p.glow = S.glow.v
        p.lid = S.lid.v; p.lidTilt = S.lt.v
        p.mouth = mouth
        p.zip = zip.value
        p.blush = S.blush.v
        p.podL = S.pL.v; p.podR = S.pR.v; p.angL = S.aL.v; p.angR = S.aR.v
        let px = BulkPose.height * s * pixelScale
        p.lod = BulkPose.lod(forPoints: px)
        let total = s * pixelScale
        p.rim = (0.9 + 0.17 * (total - 1)) / max(total, 0.01)
        p.ring = mode == .bead ? ring : -1
        p.ringAccent = ringAccent
        p.level = mode == .bead ? max(0, S.level.v) : 0
        p.glossStar = max(0, S.star.v)
        p.phones = max(0, S.ph.v)
        x = x.isFinite ? x : 0
        if mirrored {
            // Зеркало по горизонтали, но свет (блик-серп) остаётся сверху слева.
            x = -x
            tilt = -tilt
            p.ax = -p.ax
            p.lookX = -p.lookX
            swap(&p.podL, &p.podR)
            swap(&p.angL, &p.angR)
            if let o = p.orbit { p.orbit = .pi - o }
        }
        return Frame(pose: p, offset: CGPoint(x: x, y: y), scale: s, tilt: tilt, opacity: BulkGeometry.clamp(S.op.v, 0, 1))
    }

    var dropping: Bool { mode == .drop }
    var now: Double { T }
}

/// Мелкие эффекты: петли (ноты, «z», пузырьки, лучи, «!», пот, кружка) и разовые (слеза, искры, брызги, капля, волна, файл).
struct BulkFX {
    enum Loop: Hashable { case notes, zzz, bubbles, rays, excl, sweat, mug }
    enum Shot: Hashable { case tear, sparks, splash, fallDrop, ripple, fileIn, fileGrab }

    private(set) var loops: Set<Loop> = []
    private(set) var shots: [(Shot, Double)] = []

    mutating func loop(_ l: Loop) { loops.insert(l) }
    mutating func clearLoops() { loops.removeAll() }
    mutating func shot(_ s: Shot, at t: Double) { shots.append((s, t)) }
    mutating func prune(now: Double) { shots.removeAll { now - $0.1 > 1.6 } }
    var hasLoops: Bool { !loops.isEmpty }
    var hasShots: Bool { !shots.isEmpty }
}
