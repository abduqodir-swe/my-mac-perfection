import AppKit
import Core
import SwiftUI

/// Общий мозг для новых маскотов («Линза», «Огонёк», «Космо»):
/// полный протокол `MascotBrain`, все 30 состояний `BulkMood`, реальные события острова,
/// живой звук, прогресс таймера/загрузки, микрофон `MicZip`, бережный покой без нагрузки на CPU.
@Observable final class NeoMascotBrain: MascotBrain {
    nonisolated deinit {}
    /// Интервал кадров: 1/60 — активная реакция и пружины, 1/20 — ровные петли, 1/10 — ночь, до 3 с — покой.
    private(set) var interval: Double = 1.0 / 60
    /// Спрятан и прозрачность на нуле — холст можно не рисовать.
    private(set) var vanished = false

    typealias Spring = BulkBrain.Spring

    // MARK: Пружины (общие для всех трёх персонажей)

    struct Rig {
        var x = Spring(0, 170, 15)
        var y = Spring(0, 170, 15)
        var scale = Spring(1, 160, 16)
        var opacity = Spring(1, 280, 32)
        var sx = Spring(1, 300, 12)
        var sy = Spring(1, 300, 12)
        var tilt = Spring(0, 180, 13)
        var lookX = Spring(0, 150, 17)
        var lookY = Spring(0, 150, 17)
        /// Для Линзы — раскрытие лепестков (0…1); для Огонька и Космо — открытость глаз (0…1).
        var open = Spring(0.75, 420, 26)
        /// Дополнительный канал (поворот лепестков Линзы / всплеск короны Огонька / наушники Космо).
        var extra = Spring(0, 180, 15)
        /// Заполнение/уровень (зарядка, таймер, громкость).
        var level = Spring(0, 90, 16)
        /// Появление значка события (0 — спрятан, 1 — на месте; с отскоком).
        var pop = Spring(0, 260, 13)

        static let all: [WritableKeyPath<Rig, Spring>] = [
            \.x, \.y, \.scale, \.opacity, \.sx, \.sy, \.tilt, \.lookX, \.lookY, \.open, \.extra, \.level, \.pop
        ]
    }

    /// Значок события рядом с персонажем: им новые маскоты показывают, что случилось.
    enum Badge: Equatable {
        case bolt, battery(CGFloat, low: Bool), bell, check, bang, question, pause, next, sun, cup, calendar, sparkle
    }

    /// Искорка салюта: живёт в координатах персонажа, падает под своей тяжестью.
    struct Spark {
        var x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat
        var born: Double, life: Double
        var r: CGFloat
        var col: BlikRGB
    }

    @ObservationIgnored private(set) var badge: Badge?
    @ObservationIgnored private(set) var badgeAt: Double = -100
    @ObservationIgnored private var badgeUntil: Double = -100
    @ObservationIgnored private(set) var sparks: [Spark] = []
    @ObservationIgnored private var beats: [(at: Double, run: (NeoMascotBrain) -> Void)] = []

    @ObservationIgnored var S = Rig()

    // MARK: Состояние

    @ObservationIgnored private(set) var mood: BulkMood = .idle
    @ObservationIgnored private(set) var base: BulkMood = .idle
    @ObservationIgnored private(set) var place: BulkPlace = .wing
    @ObservationIgnored private(set) var now: Double = 0
    @ObservationIgnored private(set) var stateAge: Double = 0
    @ObservationIgnored private(set) var zip = MicZip()
    @ObservationIgnored private(set) var accent = BlikRGB(0xFFB020)
    @ObservationIgnored private var accentTarget = BlikRGB(0xFFB020)

    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private var lastSnap = BulkSnapshot()
    @ObservationIgnored private var hasSnap = false
    @ObservationIgnored private var reactionEnd: Double?
    @ObservationIgnored private var nextBlink: Double = 4.2
    @ObservationIgnored private var blinkEnd: Double = -1
    @ObservationIgnored private var doubleBlink = false
    @ObservationIgnored private var nextGlance: Double = 11
    @ObservationIgnored private var glanceEnd: Double = -1
    @ObservationIgnored private var glanceTarget = CGPoint.zero
    @ObservationIgnored private var fileCatchAt: Double = -100
    @ObservationIgnored private var forceWake = false
    @ObservationIgnored private var idleAt: Double = 0

    // MARK: MascotBrain

    @ObservationIgnored var manual: BulkMood?
    @ObservationIgnored var mirrored = false
    @ObservationIgnored var calm = false
    @ObservationIgnored var amp: CGFloat = 1
    @ObservationIgnored var edge: CGFloat = 16
    @ObservationIgnored var timerProgress: (() -> Double?)?
    @ObservationIgnored var downloadProgress: (() -> Double?)?
    /// 4 полосы живого звука 0…1 (если включён живой эквалайзер).
    @ObservationIgnored var bars: (() -> [CGFloat]?)?
    @ObservationIgnored var level: Double = 0.6

    /// Закреплённый набор цветов акцента под конкретный персонаж.
    @ObservationIgnored let accentFor: @MainActor (BulkMood) -> BlikRGB

    init(accentFor: @escaping @MainActor (BulkMood) -> BlikRGB = NeoMascotBrain.defaultAccent) {
        self.accentFor = accentFor
        self.accent = accentFor(.idle)
        self.accentTarget = self.accent
    }

    static func linzaAccent(_ m: BulkMood) -> BlikRGB {
        switch m {
        case .idle: BlikRGB(0x46E0C8)
        case .hover, .nod: BlikRGB(0x7CEEE0)
        case .music, .pods: BlikRGB(0xD27BFF)
        default: defaultAccent(m)
        }
    }

    static func ogonAccent(_ m: BulkMood) -> BlikRGB {
        switch m {
        case .idle, .awake: BlikRGB(0xFFB020)
        case .timer, .breakTime: BlikRGB(0x38D4FF)
        default: defaultAccent(m)
        }
    }

    static func cosmoAccent(_ m: BulkMood) -> BlikRGB {
        switch m {
        case .idle: BlikRGB(0x5AC8FA)
        case .hover, .nod: BlikRGB(0x8BE0FF)
        case .music, .pods: BlikRGB(0xC07BFF)
        default: defaultAccent(m)
        }
    }

    static func defaultAccent(_ m: BulkMood) -> BlikRGB {
        switch m {
        case .idle, .awake: BlikRGB(0xFFB020)
        case .hover, .nod: BlikRGB(0xFFD27A)
        case .music, .pods: BlikRGB(0xFF6FA3)
        case .pause, .next, .volume: BlikRGB(0xF5B971)
        case .timer, .breakTime: BlikRGB(0x4CE0D2)
        case .timeUp, .full: BlikRGB(0xFFD84D)
        case .meet, .wait: BlikRGB(0xFF9F43)
        case .think: BlikRGB(0x7C9CFF)
        case .agentDone, .downloadDone, .charge: BlikRGB(0x4ADE80)
        case .download, .drag, .shelf, .notif: BlikRGB(0x62D4FF)
        case .low20, .low, .error, .micOff: BlikRGB(0xFF5A4F)
        case .night, .away: BlikRGB(0x7384B8)
        case .wake: BlikRGB(0xFFE082)
        }
    }

    var activeLevels: [CGFloat] {
        if let live = bars?(), live.count >= 4 { return live }
        let t = now
        return (0..<4).map { i in
            let f1 = [3.6, 5.1, 4.2, 6.0][i]
            let f2 = [8.2, 6.7, 9.4, 7.5][i]
            let v = 0.45 + 0.32 * sin(t * f1 + Double(i) * 1.1) + 0.18 * sin(t * f2 + Double(i) * 0.6)
            return CGFloat(min(max(v, 0.14), 1))
        }
    }

    var fileCatchAge: Double? {
        let a = now - fileCatchAt
        return a >= 0 && a < 2.2 ? a : nil
    }

    var isBlinking: Bool { now < blinkEnd }

    func observe(_ snap: BulkSnapshot) {
        let prev = lastSnap
        lastSnap = snap
        place = snap.place
        base = snap.base
        if let v = snap.volume { level = v }
        zip.follow(snap, at: now, calm: calm)

        if manual == nil {
            if hasSnap, let r = BulkSnapshot.event(from: prev, to: snap, idle: mood == .idle) {
                trigger(r)
            } else if reactionEnd == nil {
                applyMood(snap.base, resetAge: snap.base != mood)
            }
        }
        hasSnap = true
        applyPlaceTargets()
        nudge()
    }

    func preview(_ m: BulkMood) {
        manual = m
        place = m == .shelf ? .shelf : .wing
        zip.preview(m, at: now, calm: calm)
        applyMood(m, resetAge: true)
        if m == .shelf || m == .downloadDone { fileCatchAt = now }
        stage(m)
        applyPlaceTargets()
        nudge()
    }

    func nudge() {
        forceWake = true
        if interval > 1.0 / 60 { interval = 1.0 / 60 }
        if vanished, place != .hidden { vanished = false }
    }

    private func trigger(_ m: BulkMood) {
        applyMood(m, resetAge: true)
        if let dur = m.duration { reactionEnd = now + dur } else { reactionEnd = nil }
        if m == .shelf || m == .downloadDone { fileCatchAt = now }
        stage(m)
    }

    // MARK: Сценки реакций

    /// Толчок пружины; при «Уменьшить движение» — без толчков.
    private func kick(_ kp: WritableKeyPath<Rig, Spring>, _ v: CGFloat) {
        guard !calm else { return }
        S[keyPath: kp].vel += v * amp
    }

    private func at(_ delay: Double, _ run: @escaping (NeoMascotBrain) -> Void) {
        beats.append((now + delay, run))
    }

    /// Показать значок события на `dur` секунд (nil — пока не уберут).
    private func show(_ b: Badge, for dur: Double?) {
        if badge != b || S.pop.t < 0.5 { badgeAt = now; S.pop.snap(0) }
        badge = b
        S.pop.t = 1
        badgeUntil = dur.map { now + $0 } ?? .infinity
    }

    private func hideBadge() { badgeUntil = now }

    /// Салют искорок из персонажа.
    private func burst(_ n: Int, _ col: BlikRGB, speed: CGFloat = 46, r: CGFloat = 1.2) {
        guard !calm, amp > 0.3 else { return }
        for i in 0..<n {
            let a = -CGFloat.pi / 2 + (CGFloat(i) / CGFloat(max(n - 1, 1)) - 0.5) * 2.4 + .random(in: -0.15...0.15)
            let s = speed * (0.7 + .random(in: 0...0.5)) * amp
            sparks.append(Spark(x: 0, y: -4, vx: cos(a) * s, vy: sin(a) * s, born: now,
                                life: 0.55 + .random(in: 0...0.3), r: r * (0.8 + .random(in: 0...0.4)), col: col))
        }
    }

    /// Каждая реакция — своя короткая сценка: толчки пружин по времени, значок рядом и искры.
    private func stage(_ m: BulkMood) {
        beats.removeAll()
        if m.duration != nil { hideBadge() }
        switch m {
        case .hover:
            kick(\.y, 22)
            show(.sparkle, for: 1.1)
        case .pause:
            kick(\.sy, 3); kick(\.sx, -2)
            show(.pause, for: 1.1)
        case .next:
            kick(\.x, 70); kick(\.sx, 3)
            show(.next, for: 0.9)
        case .breakTime:
            kick(\.sy, -4); kick(\.sx, 3)
            show(.cup, for: 2.2)
            at(0.9) { b in b.kick(\.sy, 3); b.kick(\.sx, -2) }
        case .timeUp:
            show(.bell, for: 2.4)
            for i in 0..<3 {
                at(0.1 + Double(i) * 0.5) { b in
                    b.kick(\.y, -80); b.kick(\.sy, -4); b.kick(\.sx, 3)
                    if i == 2 { b.burst(8, BlikRGB(0xFFE27A)) }
                }
            }
        case .meet:
            show(.calendar, for: 2.4)
            kick(\.y, 40)
            at(0.35) { $0.kick(\.y, 40) }
        case .agentDone, .downloadDone:
            kick(\.sy, -5.2); kick(\.sx, 4)
            show(.check, for: 2.0)
            at(0.18) { $0.burst(9, BlikRGB(0x9CFFB8)) }
        case .drag:
            kick(\.sy, 4)
        case .shelf:
            kick(\.sy, 5); kick(\.sx, -3.6)
        case .charge:
            // Молния, два волнующих толчка, пока шкала наполняется, и довольный салют.
            show(.bolt, for: 2.0)
            kick(\.sy, -3.4)
            at(0.35) { b in b.kick(\.sx, 4); b.kick(\.sy, -4) }
            at(0.7) { b in b.kick(\.sx, -3); b.kick(\.sy, 3) }
            at(1.2) { b in b.kick(\.y, -60); b.kick(\.sy, -4); b.burst(7, BlikRGB(0xC8FF8A)) }
        case .low20, .low:
            // Сникает: проседает вниз, батарейка почти пустая.
            let deep = m == .low
            show(.battery(deep ? 0.1 : 0.2, low: true), for: m.duration.map { $0 - 0.2 })
            kick(\.y, 40); kick(\.sy, 3); kick(\.sx, -2)
            if deep { at(0.6) { b in for i in 0..<4 { b.at(Double(i) * 0.07) { $0.kick(\.x, i % 2 == 0 ? 30 : -30) } } } }
        case .full:
            show(.battery(1, low: false), for: 1.8)
            kick(\.sy, -5.2); kick(\.sx, 4)
            at(0.15) { $0.burst(10, BlikRGB(0xFFE27A)) }
        case .awake:
            kick(\.sy, -4)
        case .notif:
            show(.bell, for: 2.2)
            kick(\.sy, 4); kick(\.sx, -3)
        case .nod:
            show(.check, for: 1.0)
            kick(\.y, 40)
            at(0.3) { $0.kick(\.y, 30) }
        case .pods:
            at(0.4) { b in b.kick(\.sy, -3); b.kick(\.sx, 2.5) }
        case .wake:
            // Потягивается, встряхивается и светлеет.
            show(.sun, for: 2.6)
            at(0.9) { b in b.kick(\.sy, -6); b.kick(\.sx, 4) }
            at(1.6) { b in for i in 0..<4 { b.at(Double(i) * 0.08) { $0.kick(\.tilt, i % 2 == 0 ? 120 : -120) } } }
            at(2.1) { $0.burst(8, BlikRGB(0xFFE6A3)) }
        case .error:
            show(.bang, for: 2.6)
            kick(\.sy, 5); kick(\.sx, -4)
            for i in 0..<4 { at(0.1 + Double(i) * 0.1) { $0.kick(\.x, i % 2 == 0 ? 70 : -70) } }
        default:
            break
        }
    }

    /// Фоновые значки: держатся, пока держится состояние.
    private func ambientBadge(_ m: BulkMood) {
        if m == .wait {
            if badge != .question || S.pop.t < 0.5 { show(.question, for: nil) }
        } else if badge == .question {
            hideBadge()
        }
    }

    private func applyMood(_ m: BulkMood, resetAge: Bool) {
        if m != mood || resetAge {
            mood = m
            stateAge = 0
            if m == .idle { idleAt = now }
        }
        accentTarget = accentFor(zip.on && m == .idle ? .micOff : m)
        ambientBadge(m)
        applyMoodTargets()
    }

    private func applyPlaceTargets() {
        switch place {
        case .wing:
            S.x.t = 0; S.y.t = 0; S.scale.t = 1; S.opacity.t = 1
        case .under:
            S.x.t = 0; S.y.t = edge + 13; S.scale.t = 0.88; S.opacity.t = 1
        case .shelf:
            S.x.t = 0; S.y.t = 0; S.scale.t = 1.06; S.opacity.t = 1
        case .hidden, .open:
            S.opacity.t = 0; S.scale.t = 0.72
        }
    }

    private func applyMoodTargets() {
        S.sx.t = 1; S.sy.t = 1; S.tilt.t = 0
        switch mood {
        case .idle:
            S.open.t = 0.76; S.extra.t = 0
        case .hover:
            S.open.t = 0.96; S.extra.t = 0.25; S.tilt.t = -5 * amp
        case .music:
            S.open.t = 0.82; S.extra.t = 1
        case .pause:
            S.open.t = 0.65; S.extra.t = 0.35
        case .next:
            S.open.t = 0.85; S.tilt.t = 9 * amp; S.extra.t = 0.6
        case .timer:
            S.open.t = 0.62; S.extra.t = 0.8
        case .breakTime:
            S.open.t = 0.72; S.extra.t = 0.3
        case .timeUp:
            S.open.t = 1.0; S.extra.t = 1
        case .meet, .wait:
            S.open.t = 0.92; S.extra.t = 0.7
        case .think:
            S.open.t = 0.68; S.extra.t = 1
        case .agentDone, .downloadDone, .full, .nod:
            S.open.t = 0.95; S.extra.t = 0.5
        case .download:
            S.open.t = 0.78; S.extra.t = 0.6
        case .drag:
            S.open.t = 0.96; S.tilt.t = -7 * amp; S.extra.t = 0.7
        case .shelf:
            S.open.t = 0.92; S.extra.t = 0.9
        case .charge:
            S.open.t = 0.88; S.extra.t = 0.8
        case .low20:
            S.open.t = 0.44; S.tilt.t = 4 * amp; S.extra.t = 0.1
        case .low:
            S.open.t = 0.30; S.tilt.t = 6 * amp; S.extra.t = 0
        case .awake:
            S.open.t = 0.98; S.extra.t = 1
        case .notif:
            S.open.t = 0.92; S.extra.t = 0.4
        case .volume:
            S.open.t = 0.45 + CGFloat(level) * 0.5; S.extra.t = CGFloat(level)
        case .pods:
            S.open.t = 0.86; S.extra.t = 1
        case .night, .away:
            S.open.t = 0.16; S.extra.t = 0
        case .wake:
            S.open.t = 0.92; S.extra.t = 0.4
        case .error:
            S.open.t = 0.36; S.extra.t = 0.2
        case .micOff:
            S.open.t = 0.02; S.extra.t = 0
        }
    }

    // MARK: Шаг симуляции

    func step(to date: Date) {
        let dt: Double
        if let last = lastDate {
            dt = min(max(date.timeIntervalSince(last), 0.001), 0.08)
        } else {
            dt = 1.0 / 60
        }
        lastDate = date
        now += dt
        stateAge += dt
        forceWake = false

        // Завершение короткой реакции -> возврат к фону.
        if manual == nil, let end = reactionEnd, now >= end {
            reactionEnd = nil
            applyMood(base, resetAge: true)
        }

        // Ночь (00:00–06:00) или долго без событий в покое.
        let effectiveMood: BulkMood = {
            if manual != nil || reactionEnd != nil || mood != .idle { return mood }
            let h = Calendar.current.component(.hour, from: date)
            if h < 6 { return .night }
            if now - idleAt > 300 { return .away }
            return .idle
        }()
        if effectiveMood != mood { applyMood(effectiveMood, resetAge: false) }

        zip.step(now)

        // Сценка: удары, чьё время пришло (удар может добавить новые).
        if !beats.isEmpty {
            let due = beats.filter { $0.at <= now }
            beats.removeAll { $0.at <= now }
            for b in due { b.run(self) }
        }
        // Значок: срок вышел — прячем; спрятался — забываем.
        if badge != nil {
            if now >= badgeUntil { S.pop.t = 0 }
            if S.pop.t == 0, S.pop.v < 0.02 { badge = nil }
        }
        // Искры: полёт с тяжестью, отжившие убираем.
        if !sparks.isEmpty {
            let g: CGFloat = 70, f = CGFloat(dt)
            for i in sparks.indices {
                sparks[i].vy += g * f
                sparks[i].x += sparks[i].vx * f
                sparks[i].y += sparks[i].vy * f
            }
            sparks.removeAll { now - $0.born > $0.life }
        }

        // Уровень таймера / загрузки / громкости.
        let targetLevel: CGFloat = {
            switch mood {
            case .timer: return CGFloat(timerProgress?() ?? (0.68 + 0.15 * sin(now * 0.5)))
            case .download: return CGFloat(downloadProgress?() ?? ((now * 0.28).truncatingRemainder(dividingBy: 1)))
            case .volume: return CGFloat(level)
            case .charge: return CGFloat(min(1, 0.22 + stateAge * 0.42))
            case .low20: return 0.2
            case .low: return 0.1
            case .full: return 1
            default: return 0
            }
        }()
        S.level.t = targetLevel

        // Автоморгание и редкие взгляды только в спокойных состояниях.
        let canBlink = !calm && !zip.on && (mood == .idle || mood == .hover || mood == .music || mood == .timer || mood == .think)
        if canBlink {
            if now >= nextBlink {
                blinkEnd = now + 0.15
                if doubleBlink {
                    doubleBlink = false
                    nextBlink = now + 4.8 + Double(abs(sin(now * 3.7))) * 4.5
                } else {
                    doubleBlink = Int(now * 10) % 5 == 0
                    nextBlink = doubleBlink ? now + 0.24 : now + 4.5 + Double(abs(sin(now * 2.9))) * 4.8
                }
            }
        } else {
            blinkEnd = -1
        }

        // Редкий живой взгляд в покое.
        if mood == .idle && !calm && amp > 0.3 {
            if now >= nextGlance {
                glanceEnd = now + 1.5
                let dir: CGFloat = sin(now * 1.7) >= 0 ? 1 : -1
                glanceTarget = CGPoint(x: dir * 0.65 * amp, y: -0.25 * amp)
                nextGlance = now + 12 + Double(abs(cos(now * 1.3))) * 14
            }
        } else {
            glanceEnd = -1
        }

        // Цели взгляда и моргания.
        switch mood {
        case .think:
            S.lookX.t = CGFloat(sin(now * 1.7)) * 0.72 * amp
            S.lookY.t = -0.52 * amp
        case .hover, .drag:
            S.lookX.t = -0.45 * amp
            S.lookY.t = 0.28 * amp
        case .next:
            S.lookX.t = 0.75 * amp
            S.lookY.t = 0
        case .wait, .meet:
            S.lookX.t = CGFloat(sin(now * 3.2)) * 0.45 * amp
            S.lookY.t = 0.12 * amp
        case .idle where now < glanceEnd:
            S.lookX.t = glanceTarget.x
            S.lookY.t = glanceTarget.y
        default:
            S.lookX.t = 0; S.lookY.t = 0
        }

        // Временное закрытие на моргание или микрофон.
        let baseOpen = S.open.t
        if zip.on || mood == .micOff {
            S.open.t = 0.02
        } else if isBlinking {
            S.open.t = 0.04
        }

        // Плавная интерполяция цвета акцента.
        let wantCol = accentFor(zip.on && mood == .idle ? .micOff : mood)
        accentTarget = wantCol
        let k = CGFloat(1 - exp(-7.5 * dt))
        accent = BlikRGB(
            r: accent.r + (accentTarget.r - accent.r) * k,
            g: accent.g + (accentTarget.g - accent.g) * k,
            b: accent.b + (accentTarget.b - accent.b) * k
        )

        // Интеграция пружин мелкими шагами (стабильно на любом dt).
        let subSteps = max(1, Int(ceil(dt / (1.0 / 120))))
        let h = CGFloat(dt) / CGFloat(subSteps)
        for _ in 0..<subSteps {
            for kp in Rig.all { S[keyPath: kp].step(h, calm: calm) }
        }
        // Восстановим цель open после моргания.
        if isBlinking { S.open.t = baseOpen }

        // Спрятан полностью?
        vanished = place == .hidden && S.opacity.v < 0.015

        // Подбор экономной частоты кадров.
        updateInterval()
    }

    private func updateInterval() {
        if vanished { interval = 0.5; return }
        // Постоянный «?» ожидания анимируется ровной петлёй, остальные значки — живой реакцией.
        let badgeLive = badge != nil && badge != .question
        let moving = forceWake || zip.moving || isBlinking || fileCatchAge != nil || !allSettled
            || !beats.isEmpty || !sparks.isEmpty || badgeLive
        if moving {
            interval = 1.0 / 60
            return
        }
        switch mood {
        case .music, .timeUp, .error, .wake, .pods, .volume:
            interval = calm ? 1.0 / 12 : 1.0 / 30
        case .think, .timer, .download, .charge, .wait, .meet, .drag, .awake:
            interval = calm ? 1.0 / 10 : 1.0 / 20
        case .night, .away:
            interval = calm ? 2.0 : 1.0 / 10
        default:
            if calm {
                interval = 3.0
            } else {
                let until = max(0, min(nextBlink - now, min(nextGlance - now, (reactionEnd ?? .infinity) - now)))
                interval = mascotRestInterval(current: interval, untilEvent: until)
            }
        }
    }

    private var allSettled: Bool {
        Rig.all.allSatisfy { S[keyPath: $0].settled }
    }
}

extension BulkMood {
    /// Реакции на питание: шкала уровня показывает заряд.
    var isBattery: Bool { self == .charge || self == .full || self == .low20 || self == .low }
}

// MARK: - Общие векторные элементы для новых маскотов

enum NeoDraw {
    static func color(_ rgb: BlikRGB, alpha: Double = 1) -> Color {
        Color(red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b)).opacity(alpha)
    }

    static func blend(_ a: BlikRGB, _ b: BlikRGB, _ t: CGFloat) -> BlikRGB {
        let u = min(max(t, 0), 1)
        return BlikRGB(r: a.r + (b.r - a.r) * u, g: a.g + (b.g - a.g) * u, b: a.b + (b.b - a.b) * u)
    }

    /// Аккуратная карточка файла (ловля в полке / загрузка готова).
    static func drawFile(in ctx: GraphicsContext, at p: CGPoint, scale: CGFloat = 1, alpha: Double = 1) {
        guard alpha > 0.01 else { return }
        var c = ctx
        c.opacity *= alpha
        c.translateBy(x: p.x, y: p.y)
        c.scaleBy(x: scale, y: scale)
        let sheet = Path(roundedRect: CGRect(x: -4.6, y: -5.8, width: 9.2, height: 11.6), cornerRadius: 1.8)
        c.fill(sheet, with: .color(Color(hex: 0xF2F5FA)))
        var fold = Path()
        fold.move(to: CGPoint(x: 1.2, y: -5.8))
        fold.addLine(to: CGPoint(x: 4.6, y: -2.4))
        fold.addLine(to: CGPoint(x: 1.2, y: -2.4))
        fold.closeSubpath()
        c.fill(fold, with: .color(Color(hex: 0xC2CCDC)))
        var lines = Path()
        lines.move(to: CGPoint(x: -2.6, y: -0.6)); lines.addLine(to: CGPoint(x: 2.4, y: -0.6))
        lines.move(to: CGPoint(x: -2.6, y: 1.8)); lines.addLine(to: CGPoint(x: 2.4, y: 1.8))
        lines.move(to: CGPoint(x: -2.6, y: 4.0)); lines.addLine(to: CGPoint(x: 0.9, y: 4.0))
        c.stroke(lines, with: .color(Color(hex: 0x8F9BB0)), style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
    }

    /// Крошечная дымящаяся чашка эспрессо («Не спать»).
    static func drawCoffee(in ctx: GraphicsContext, at p: CGPoint, now: Double, tint: Color) {
        var c = ctx
        c.translateBy(x: p.x, y: p.y)
        let cup = Path(roundedRect: CGRect(x: -3.6, y: -3.0, width: 7.2, height: 6.0), cornerRadius: 1.6)
        c.fill(cup, with: .color(Color(hex: 0xFFF7E6)))
        c.stroke(Path(ellipseIn: CGRect(x: 2.8, y: -1.8, width: 2.8, height: 3.0)), with: .color(Color(hex: 0xFFF7E6)), lineWidth: 1.05)
        let rim = Path(roundedRect: CGRect(x: -3.0, y: -2.5, width: 6.0, height: 1.3), cornerRadius: 0.6)
        c.fill(rim, with: .color(Color(hex: 0x5A341C)))
        for i in 0..<2 {
            let ph = (now * 0.9 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            var steam = Path()
            let sx = CGFloat(i == 0 ? -1.2 : 1.2)
            steam.move(to: CGPoint(x: sx, y: -4.0 - CGFloat(ph) * 2.8))
            steam.addQuadCurve(to: CGPoint(x: sx, y: -8.2 - CGFloat(ph) * 3.0),
                               control: CGPoint(x: sx + CGFloat(sin(now * 4 + Double(i))) * 1.4, y: -6.1 - CGFloat(ph) * 2.9))
            c.stroke(steam, with: .color(tint.opacity(0.7 * (1 - ph))), style: StrokeStyle(lineWidth: 0.8, lineCap: .round))
        }
    }

    /// Четырёхлучевая искорка.
    static func starPath(center: CGPoint, outer: CGFloat, inner: CGFloat, rot: CGFloat = 0) -> Path {
        var p = Path()
        for i in 0..<8 {
            let a = rot + CGFloat(i) * .pi / 4
            let r = i.isMultiple(of: 2) ? outer : inner
            let pt = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    /// Плавающие «z» во сне.
    static func drawZees(in ctx: GraphicsContext, origin: CGPoint, now: Double, color: Color, mirror: Bool) {
        for i in 0..<2 {
            let u = (now * 0.55 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            let alpha = u < 0.2 ? u / 0.2 : 1 - (u - 0.2) / 0.8
            var c = ctx
            c.opacity *= alpha * 0.85
            let dx = CGFloat(u) * 5.5
            let dy = -CGFloat(u) * 10.5
            c.translateBy(x: origin.x + dx, y: origin.y + dy)
            let s = CGFloat(0.65 + 0.45 * u) * (i == 0 ? 1.0 : 0.78)
            c.scaleBy(x: (mirror ? -1 : 1) * s, y: s)
            var z = Path()
            z.move(to: CGPoint(x: -2.0, y: -2.0))
            z.addLine(to: CGPoint(x: 2.0, y: -2.0))
            z.addLine(to: CGPoint(x: -2.0, y: 2.0))
            z.addLine(to: CGPoint(x: 2.0, y: 2.0))
            c.stroke(z, with: .color(color), style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: События: значок и искры

    /// Рисует значок события и искры поверх персонажа. `ctx` — холст без поворота и сжатия персонажа,
    /// `origin` — где сейчас его центр: значок не мнётся вместе с телом и не зеркалится.
    static func drawEvents(brain: NeoMascotBrain, in ctx: GraphicsContext, origin: CGPoint) {
        let mx: CGFloat = brain.mirrored ? -1 : 1
        let sc = max(0.2, brain.S.scale.v)
        for s in brain.sparks {
            let age = brain.now - s.born
            let a = max(0, 1 - age / s.life)
            let r = s.r * CGFloat(0.6 + 0.4 * a)
            let p = CGPoint(x: origin.x + s.x * mx * sc, y: origin.y + s.y * sc)
            ctx.fill(starPath(center: p, outer: r * 2.1, inner: r * 0.7, rot: CGFloat(age * 6)),
                     with: .color(color(s.col, alpha: a)))
        }
        guard let badge = brain.badge else { return }
        let pop = brain.S.pop.v
        guard pop > 0.02 else { return }
        // В крыле — сверху снаружи; под островом — сбоку, чтобы не залезать на край острова.
        let off = brain.place == .under ? CGPoint(x: 18, y: -1) : CGPoint(x: 15, y: -5.5)
        var c = ctx
        c.translateBy(x: origin.x + off.x * mx * sc, y: origin.y + off.y * sc)
        c.scaleBy(x: pop * sc, y: pop * sc)
        c.opacity *= Double(min(1, pop * 1.4))
        drawBadge(badge, age: brain.now - brain.badgeAt, now: brain.now, accent: brain.accent, in: c)
    }

    /// Значок в круглой тёмной подложке радиусом ~5,5 pt, центр — в нуле.
    static func drawBadge(_ b: NeoMascotBrain.Badge, age: Double, now: Double, accent: BlikRGB, in ctx: GraphicsContext) {
        let disc = Path(ellipseIn: CGRect(x: -5.8, y: -5.8, width: 11.6, height: 11.6))
        ctx.fill(disc, with: .color(Color(hex: 0x14171F)))
        ctx.stroke(disc, with: .color(.white.opacity(0.14)), lineWidth: 0.6)
        let green = Color(hex: 0x4ADE80), yellow = Color(hex: 0xFFD84D), red = Color(hex: 0xFF5A4F)
        let white = Color(hex: 0xF4F6FA)
        let round = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
        switch b {
        case .bolt:
            var p = Path()
            p.move(to: CGPoint(x: 0.9, y: -4.2)); p.addLine(to: CGPoint(x: -2.4, y: 0.6)); p.addLine(to: CGPoint(x: -0.1, y: 0.6))
            p.addLine(to: CGPoint(x: -0.9, y: 4.2)); p.addLine(to: CGPoint(x: 2.4, y: -0.8)); p.addLine(to: CGPoint(x: 0.1, y: -0.8))
            p.closeSubpath()
            let glow = 0.75 + 0.25 * sin(now * 9)
            ctx.fill(p, with: .color(yellow.opacity(glow)))
        case .battery(let level, let low):
            let body = CGRect(x: -3.9, y: -2.3, width: 7.0, height: 4.6)
            let blink = low ? (0.45 + 0.55 * abs(sin(now * 5))) : 1
            let tint = low ? red : green
            ctx.stroke(Path(roundedRect: body, cornerRadius: 1.1), with: .color(white.opacity(0.9)), lineWidth: 0.8)
            ctx.fill(Path(roundedRect: CGRect(x: 3.3, y: -1.1, width: 1.0, height: 2.2), cornerRadius: 0.4), with: .color(white.opacity(0.9)))
            let fill = CGRect(x: body.minX + 1, y: body.minY + 1, width: max(0.8, (body.width - 2) * min(max(level, 0), 1)), height: body.height - 2)
            ctx.fill(Path(roundedRect: fill, cornerRadius: 0.5), with: .color(tint.opacity(blink)))
        case .bell:
            // Колокольчик раскачивается и затихает.
            var c = ctx
            c.rotate(by: .radians(sin(age * 16) * 0.5 * exp(-age * 1.6)))
            var p = Path()
            p.move(to: CGPoint(x: -3.4, y: 2.0))
            p.addQuadCurve(to: CGPoint(x: -2.2, y: -1.6), control: CGPoint(x: -2.4, y: 1.0))
            p.addQuadCurve(to: CGPoint(x: 2.2, y: -1.6), control: CGPoint(x: 0, y: -5.0))
            p.addQuadCurve(to: CGPoint(x: 3.4, y: 2.0), control: CGPoint(x: 2.4, y: 1.0))
            p.closeSubpath()
            c.fill(p, with: .color(yellow))
            c.fill(Path(ellipseIn: CGRect(x: -1.0, y: 2.1, width: 2.0, height: 1.6)), with: .color(yellow))
        case .check:
            // Галочка дорисовывается за 0,3 с.
            var p = Path()
            p.move(to: CGPoint(x: -2.8, y: 0.2)); p.addLine(to: CGPoint(x: -0.8, y: 2.3)); p.addLine(to: CGPoint(x: 3.0, y: -2.2))
            let t = CGFloat(min(1, age / 0.3))
            ctx.stroke(p.trimmedPath(from: 0, to: t), with: .color(green), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        case .bang:
            var p = Path()
            p.move(to: CGPoint(x: 0, y: -3.6)); p.addLine(to: CGPoint(x: 0, y: 0.9))
            ctx.stroke(p, with: .color(red), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: -0.9, y: 2.2, width: 1.8, height: 1.8)), with: .color(red))
        case .question:
            let breathe = 0.7 + 0.3 * sin(now * 3.1)
            var p = Path()
            p.addArc(center: CGPoint(x: 0, y: -1.5), radius: 2.0, startAngle: .degrees(190), endAngle: .degrees(80), clockwise: false)
            p.addLine(to: CGPoint(x: 0, y: 1.2))
            let col = color(accent).opacity(breathe)
            ctx.stroke(p, with: .color(col), style: round)
            ctx.fill(Path(ellipseIn: CGRect(x: -0.8, y: 2.4, width: 1.6, height: 1.6)), with: .color(col))
        case .pause:
            for x: CGFloat in [-1.7, 1.7] {
                ctx.fill(Path(roundedRect: CGRect(x: x - 0.8, y: -3, width: 1.6, height: 6), cornerRadius: 0.6), with: .color(white))
            }
        case .next:
            // Два шеврона бегут вперёд.
            let shift = CGFloat(min(1, age / 0.35)) * 1.0
            var p = Path()
            for x: CGFloat in [-2.4, 0.6] {
                p.move(to: CGPoint(x: x + shift, y: -2.6)); p.addLine(to: CGPoint(x: x + 2.2 + shift, y: 0)); p.addLine(to: CGPoint(x: x + shift, y: 2.6))
            }
            ctx.stroke(p, with: .color(white), style: round)
        case .sun:
            var c = ctx
            c.rotate(by: .radians(now * 0.9))
            c.fill(Path(ellipseIn: CGRect(x: -1.8, y: -1.8, width: 3.6, height: 3.6)), with: .color(yellow))
            var rays = Path()
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                rays.move(to: CGPoint(x: cos(a) * 2.8, y: sin(a) * 2.8))
                rays.addLine(to: CGPoint(x: cos(a) * 4.1, y: sin(a) * 4.1))
            }
            c.stroke(rays, with: .color(yellow), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        case .cup:
            var c = ctx
            c.translateBy(x: -0.6, y: 1.6)
            c.scaleBy(x: 0.72, y: 0.72)
            drawCoffee(in: c, at: .zero, now: now, tint: white)
        case .calendar:
            let page = CGRect(x: -3.4, y: -3.2, width: 6.8, height: 6.6)
            ctx.fill(Path(roundedRect: page, cornerRadius: 1.2), with: .color(white))
            ctx.fill(Path(roundedRect: CGRect(x: page.minX, y: page.minY, width: page.width, height: 2.0), cornerRadius: 1.0), with: .color(red))
            ctx.fill(Path(ellipseIn: CGRect(x: -1.0, y: 0.2, width: 2.0, height: 2.0)), with: .color(Color(hex: 0x14171F)))
        case .sparkle:
            let tw = 0.8 + 0.2 * sin(now * 8)
            ctx.fill(starPath(center: .zero, outer: 4.0 * CGFloat(tw), inner: 1.3, rot: CGFloat(now * 1.5)), with: .color(color(accent)))
        }
    }

    /// 3D-орбитальные искры («ИИ думает»).
    static func drawOrbitSparks(in ctx: GraphicsContext, now: Double, rx: CGFloat, ry: CGFloat, front: Bool, color: Color) {
        for i in 0..<3 {
            let a = now * 2.5 + Double(i) * (.pi * 2 / 3)
            let z = sin(a)
            if (z >= 0) != front { continue }
            let x = CGFloat(cos(a)) * rx
            let y = CGFloat(z) * ry - 2
            let scale = CGFloat(0.68 + (z + 1) * 0.26)
            let star = starPath(center: CGPoint(x: x, y: y), outer: 2.6 * scale, inner: 0.9 * scale, rot: CGFloat(now * 2 + Double(i)))
            ctx.fill(star, with: .color(color.opacity(front ? 0.95 : 0.45)))
        }
    }
}
