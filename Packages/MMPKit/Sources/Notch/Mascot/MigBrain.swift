import AppKit
import Core
import SwiftUI

/// Мозг Мига: те же события острова, что у остальных маскотов, но говорит он только глазами и знаками.
/// Почти неподвижен, моргает раз в 6–12 с, раз в 45–120 с делает одно микродействие, на событие —
/// одна честная эмоция и снова покой. Когда оба крыла заняты событием, глаза ныряют за камеру
/// и выглядывают из капли-подбородка под ней.
@Observable final class MigBrain: MascotBrain {
    nonisolated deinit {}
    /// Интервал кадров: 1/60 — движение, 1/30 — мягкие петли (агент думает), 0,25 — покой.
    private(set) var interval: Double = 1.0 / 60
    /// Спрятан и прозрачность дошла до нуля: холст пуст, кадры можно не считать.
    private(set) var vanished = false

    /// Пружина, у которой жёсткость можно менять на одну цель (медленное веко, быстрый нырок).
    struct Spring {
        var v: CGFloat
        var t: CGFloat
        var vel: CGFloat = 0
        var k: CGFloat
        var d: CGFloat
        let k0: CGFloat
        let d0: CGFloat
        init(_ v: CGFloat, _ k: CGFloat, _ d: CGFloat) { self.v = v; t = v; self.k = k; self.d = d; k0 = k; d0 = d }
        mutating func to(_ x: CGFloat, _ kk: CGFloat? = nil, _ dd: CGFloat? = nil) { t = x; k = kk ?? k0; d = dd ?? d0 }
        mutating func snap(_ x: CGFloat) { v = x; t = x; vel = 0 }
        mutating func step(_ h: CGFloat, calm: Bool) {
            let c = calm ? max(d, 2 * sqrt(k)) : d
            vel += (-k * (v - t) - c * vel) * h
            v += vel * h
        }
        var settled: Bool { abs(v - t) < 0.004 && abs(vel) < 0.03 }
    }

    struct Eye {
        var x: Spring, y = Spring(0, 200, 17), w = Spring(7, 300, 18), h = Spring(13, 300, 18)
        var lid = Spring(0, 260, 22), tilt = Spring(0, 220, 22), sm = Spring(0, 240, 22), rot = Spring(0, 200, 16)
        var a = Spring(1, 200, 24), pop = Spring(1, 520, 24)
        init(x: CGFloat, k: CGFloat, d: CGFloat) { self.x = Spring(x, k, d) }
        static let all: [WritableKeyPath<Eye, Spring>] = [\.x, \.y, \.w, \.h, \.lid, \.tilt, \.sm, \.rot, \.a, \.pop]
    }

    struct Rig {
        var L = Eye(x: -7, k: 150, d: 15), R = Eye(x: 7, k: 170, d: 16)
        var gx = Spring(0, 150, 17), gy = Spring(0, 150, 17), chin = Spring(0, 210, 15), ringA = Spring(0, 120, 20)
        var mo = Spring(0, 240, 18), mA = Spring(0, 200, 22), mw = Spring(4, 220, 18), mc = Spring(0, 220, 18)
        var face = Spring(1, 320, 36), ph = Spring(0, 190, 15), arm = Spring(0, 120, 14)
        static let solo: [WritableKeyPath<Rig, Spring>] = [\.gx, \.gy, \.chin, \.ringA, \.mo, \.mA, \.mw, \.mc, \.face, \.ph, \.arm]
        static let all: [WritableKeyPath<Rig, Spring>] = solo + Eye.all.map { (\Rig.L).appending(path: $0) } + Eye.all.map { (\Rig.R).appending(path: $0) }
    }

    @ObservationIgnored var S = Rig()

    /// Где глаза: в своём крыле, кольцом, за камерой, в соседнем крыле, по одному в каждом, в подбородке.
    enum Slot { case rest, ring, tuck, leftWing, split, chin }

    /// Процедурные сдвиги на кадр (эквалайзер, стук, дрожь) — поверх пружин.
    private struct Off {
        var dx: [CGFloat] = [0, 0], dy: [CGFloat] = [0, 0], rot: [CGFloat] = [0, 0], sc: [CGFloat] = [1, 1], hs: [CGFloat] = [1, 1]
    }

    // MARK: Цвета

    enum Tone {
        case idle, joy, focus, think, urgent, err, ok, night, low
        var rgb: BlikRGB {
            switch self {
            case .idle: BlikRGB(0xF4EFE6)
            case .joy: BlikRGB(0xFFC861)
            case .focus: BlikRGB(0x62D2FF)
            case .think: BlikRGB(0xB497FF)
            case .urgent: BlikRGB(0xFF7A93)
            case .err: BlikRGB(0xFF5B57)
            case .ok: BlikRGB(0x6FF2CF)
            case .night: BlikRGB(0x8E86D9)
            case .low: BlikRGB(0xE3A95C)
            }
        }
    }

    // MARK: Состояние

    @ObservationIgnored private(set) var mood: BulkMood = .idle
    @ObservationIgnored private var base: BulkMood = .idle
    @ObservationIgnored private var reactionEnd: Double?
    @ObservationIgnored private var place: BulkPlace = .wing
    @ObservationIgnored private var slot: Slot = .rest
    @ObservationIgnored private var col = Tone.idle.rgb
    @ObservationIgnored private var colT = Tone.idle.rgb
    @ObservationIgnored private var colRate: CGFloat = 8
    @ObservationIgnored private var glyphs: [MigGlyph?] = [nil, nil]
    @ObservationIgnored private var blinks: [(t: Double, sides: [Int])] = []
    @ObservationIgnored private var nextBlink: Double = 3
    @ObservationIgnored private var blinkOK = true
    @ObservationIgnored private var blinkMul: Double = 1
    @ObservationIgnored private var gazeT: CGPoint?
    @ObservationIgnored private var O = Off()
    @ObservationIgnored private var ring: CGFloat = 0
    @ObservationIgnored private var lively: Double = 0
    @ObservationIgnored private var beat0: Double = 0
    @ObservationIgnored private var sh0: Double = -100
    @ObservationIgnored private var kn: Double = -100
    @ObservationIgnored private var nod0: Double = -100
    @ObservationIgnored private var nextKnock: Double = .infinity
    @ObservationIgnored private var nextZ: Double = .infinity
    @ObservationIgnored private var fileAt: Double?
    @ObservationIgnored private(set) var particles: [MigParticle] = []
    @ObservationIgnored private var nextAct: Double = 30
    @ObservationIgnored private var actIdx = 0
    @ObservationIgnored private var lastDive: Double = -1000
    @ObservationIgnored private var flags: [String: Double] = [:]
    /// Молния под глазами (микрофон выключен) и когда кивнуть, застегнув её.
    @ObservationIgnored private var zip = MicZip()

    @ObservationIgnored var edge: CGFloat = 16
    /// Центр острова (под камерой) относительно дома, pt; слева — тоже в «правой» системе, зеркалит холст.
    @ObservationIgnored var center: CGFloat = -115
    @ObservationIgnored var mirrored = false
    @ObservationIgnored var calm = false
    @ObservationIgnored var amp: CGFloat = 1
    /// Уровни звука (бас, середина) для глаз-эквалайзера; nil — имитация.
    @ObservationIgnored var audio: (() -> (CGFloat, CGFloat)?)?
    @ObservationIgnored var timerProgress: (() -> Double?)?
    @ObservationIgnored var downloadProgress: (() -> Double?)?
    @ObservationIgnored var manual: BulkMood?
    @ObservationIgnored private var ambientAt: Double = 0
    @ObservationIgnored private var away = false
    /// Потолок шага часов: в покое кадры редкие, и шаг должен покрывать весь промежуток.
    @ObservationIgnored private var restCap: Double = 1

    // MARK: Часы и очередь

    @ObservationIgnored private var T: Double = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var tt: Double = 0
    @ObservationIgnored private var token = 0
    private struct Beat { let t: Double; let tok: Int?; let fn: (MigBrain) -> Void }
    @ObservationIgnored private var queue: [Beat] = []
    @ObservationIgnored private var lastSnap = BulkSnapshot()
    @ObservationIgnored private let log = Log.logger("Mig")

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.react(.wake) }
        }
    }

    var now: Double { T }

    private func at(_ sec: Double, _ fn: @escaping (MigBrain) -> Void) { queue.append(Beat(t: T + sec, tok: token, fn: fn)) }
    private func atG(_ sec: Double, _ fn: @escaping (MigBrain) -> Void) { queue.append(Beat(t: T + sec, tok: nil, fn: fn)) }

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

    private var lively_: Bool { !calm && amp >= 0.5 }
    /// Сила процедурных движений: «Тихо» — почти ничего, «Живо» — чуть больше.
    private var A: CGFloat { calm ? 0 : amp < 0.6 ? 0.45 : amp > 1.2 ? 1.35 : 1 }
    /// Множитель интервалов: тише — реже.
    private var fq: Double { amp < 0.6 ? 1.6 : amp > 1.2 ? 0.75 : 1 }

    private func tone(_ t: Tone, rate: CGFloat = 8) { colT = t.rgb; colRate = rate }

    private func eyes(_ sides: [Int] = [0, 1], _ fn: (inout Eye) -> Void) {
        for s in sides { if s == 0 { fn(&S.L) } else { fn(&S.R) } }
    }

    private func size(_ w: CGFloat, _ h: CGFloat, _ k: CGFloat? = nil, _ d: CGFloat? = nil, sides: [Int] = [0, 1]) {
        eyes(sides) { $0.w.to(w, k, d); $0.h.to(h, k, d) }
    }

    private func lids(_ lid: CGFloat, tilt: CGFloat? = nil, _ k: CGFloat? = nil, _ d: CGFloat? = nil, sides: [Int] = [0, 1]) {
        eyes(sides) { e in e.lid.to(lid, k, d); if let tilt { e.tilt.to(tilt) } }
    }

    private func smile(_ s: CGFloat, sides: [Int] = [0, 1]) { eyes(sides) { $0.sm.to(s) } }

    private var stdSize: (CGFloat, CGFloat) { place == .under ? (5.6, 10.4) : place == .shelf ? (9, 16) : (7, 13) }

    private func lay(_ s: Slot, k: CGFloat = 150, d: CGFloat = 15) {
        slot = s
        S.L.x.to(S.L.x.t, k, d)
        S.R.x.to(S.R.x.t, k * 1.13, d + 1)
        applySlot()
    }

    /// Цели глаз по раскладке — каждый кадр: остров меняет ширину, центр под камерой едет.
    private func applySlot() {
        let c = center
        let (l, r, y): (CGFloat, CGFloat, CGFloat) = switch slot {
        case .rest: place == .shelf ? (-9, 9, 0) : (-7, 7, 0)
        case .ring: (-9, 9, 0)
        case .tuck: (-27, -17, 0)
        case .leftWing: (2 * c - 7, 2 * c + 7, 0)
        case .split: (2 * c, 0, 0)
        case .chin: (c - 6.5, c + 6.5, edge + 9)
        }
        S.L.x.t = l; S.R.x.t = r
        S.L.y.t = y; S.R.y.t = y
    }

    private var baseSlot: Slot { place == .under ? .chin : .rest }
    private var baseChin: CGFloat { place == .under ? 19 : 0 }

    /// Моргание: 75 мс закрыть, 40 мс держать, 160 мс открыть.
    private func blink(_ delay: Double = 0, sides: [Int] = [0, 1]) { blinks.append((T + delay, sides)) }

    private func blinkAmt(_ side: Int) -> CGFloat {
        var b = 0.0
        for q in blinks where q.sides.contains(side) {
            let x = (T - q.t) * 1000
            guard x >= 0 else { continue }
            var y = x < 75 ? x / 75 : x < 115 ? 1 : max(0, 1 - (x - 115) / 160)
            y = y * y * (3 - 2 * y)
            b = max(b, y)
        }
        return CGFloat(b)
    }

    /// Знак — только через моргание: закрыть, подменить на закрытом кадре, раскрыть пружиной.
    private func glyph(_ sides: [Int], _ g: MigGlyph?, at delay: Double = 0) {
        at(delay) { b in
            for s in sides where b.glyphs[s] != g {
                b.blink(sides: [s])
                b.at(0.078) { b in
                    b.glyphs[s] = g
                    if s == 0 { if !b.calm { b.S.L.pop.snap(0.7) }; b.S.L.pop.to(1, 520, 24) } else { if !b.calm { b.S.R.pop.snap(0.7) }; b.S.R.pop.to(1, 520, 24) }
                }
            }
        }
    }

    private func knock() { kn = T }

    private func sparks(_ n: Int) {
        guard lively_ else { return }
        let inChin = slot == .chin
        for _ in 0..<n {
            let x = inChin ? center + .random(in: -16...16) : .random(in: -19...19)
            let y = inChin ? edge + .random(in: 3...14) : .random(in: -9...9)
            particles.append(MigParticle(kind: .spark, x: x, y: y, vx: .random(in: -5...5), vy: -.random(in: 3...9), ay: 0,
                                         life: 0, max: .random(in: 0.7...1.2), s: .random(in: 0.5...0.85), r: 0, vr: .random(in: -150...150),
                                         wob: 0, grow: 0, color: col))
        }
    }

    private func zee() {
        guard lively_, slot != .tuck else { return }
        let inChin = slot == .chin
        particles.append(MigParticle(kind: .zee, x: inChin ? center + 14 : 16, y: inChin ? edge + 10 : 7, vx: 0, vy: -6, ay: 0,
                                     life: 0, max: 2.6, s: 0.75, r: 0, vr: 0, wob: 1.2, grow: 0.4, color: col))
    }

    // MARK: Входы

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

    /// Застегнул молнию — один короткий кивок глазами.
    private func zipNod() {
        guard !calm else { return }
        atG(MicZip.length + 0.02) { $0.nod0 = $0.T }
    }

    func react(_ m: BulkMood) {
        if mood == .wait, m.duration != nil, m != .agentDone { return }
        enter(m)
        interval = 1.0 / 60
    }

    /// Вызывается из обновления острова — частоту меняем не посреди него.
    func nudge() { DispatchQueue.main.async { [weak self] in if let self, self.interval > 0.25 { self.interval = 0.25 } } }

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
            S.face.to(0)
        case .under:
            // Оба крыла заняты: глаза ныряют за камеру и выглядывают из капли-подбородка.
            S.face.to(1)
            if was == .hidden { S.face.snap(0); S.face.to(1) }
            lay(.chin, k: 95, d: 13.5)
            S.chin.to(baseChin)
            let (w, h) = stdSize
            size(w, h)
        case .wing, .shelf:
            if was == .hidden { S.face.snap(0) }
            S.face.to(1)
            lay(.rest, k: 120, d: 14)
            S.chin.to(0)
            let (w, h) = stdSize
            size(w, h)
        }
    }

    // MARK: Вход в состояние

    static func duration(_ m: BulkMood) -> Double? {
        switch m {
        case .idle, .music, .timer, .think, .wait, .download, .night, .away, .micOff: nil
        case .hover: 1.8
        case .pause: 1.2
        case .next: 1.6
        case .breakTime: 2.6
        case .timeUp: 4.4
        case .meet: 2.4
        case .agentDone: 3.0
        case .downloadDone: 3.4
        case .drag: 1.8
        case .shelf: 3.0
        case .charge: 3.4
        case .low20: 3.0
        case .low: 3.4
        case .full: 2.0
        case .awake: 2.4
        case .notif: 3.0
        case .nod: 1.2
        case .volume: 1.2
        case .pods: 2.8
        case .wake: 4.4
        case .error: 2.6
        }
    }

    private func enter(_ m: BulkMood) {
        log.debug("enter \(m.rawValue, privacy: .public) base=\(self.base.rawValue, privacy: .public)")
        token += 1
        mood = m
        tt = 0
        flags = [:]
        reactionEnd = Self.duration(m).map { T + $0 * (calm ? 0.8 : 1) }
        glyphs = [nil, nil]; S.L.pop.snap(1); S.R.pop.snap(1)
        gazeT = nil; fileAt = nil; nextKnock = .infinity; nextZ = .infinity; sh0 = -100; kn = -100; nod0 = -100
        blinkOK = true; blinkMul = 1
        S.ringA.to(0); S.mo.to(0); S.mA.to(0); S.mc.to(0); S.mw.to(4); S.ph.to(0); S.arm.to(0); S.chin.to(baseChin)
        if place != .hidden { S.face.to(1) }
        lay(baseSlot)
        let (w, h) = stdSize
        eyes { e in
            e.w.to(w); e.h.to(h); e.lid.to(0); e.tilt.to(0); e.sm.to(0); e.rot.to(0); e.a.to(1)
        }
        tone(.idle)
        switch m {
        case .idle:
            nextAct = T + (manual == .idle ? 2.5 : Double.random(in: 45...120) * fq)
        case .hover:
            // Наведение: выходит в оба крыла (если левое свободно), глаза распахиваются, правый — как поднятая бровь.
            if place == .wing, lastSnap.sideFree || manual != nil { lay(.split, k: 110, d: 14) }
            size(w * 1.09, h * 1.08); S.R.h.to(h * 1.17)
            gazeT = CGPoint(x: -1.4, y: 1.6)
            at(1.4) { b in b.lay(b.baseSlot); b.size(w, h); b.gazeT = nil }
        case .music:
            // Глаза-месяцы и есть эквалайзер: левый — бас, правый — середина. 8 с во всю силу, потом вполсилы.
            tone(.joy); smile(0.8); beat0 = T; lively = T + 8; blinkOK = false
        case .pause:
            tone(.joy); smile(0); size(w * 1.1, h * 1.04)
            at(0.6) { b in b.tone(.idle); b.size(w, h) }
        case .next:
            tone(.joy); smile(0.8); lively = T + 8
            gazeT = CGPoint(x: 2.4, y: 0)
            at(0.5) { $0.gazeT = nil }
            glyph([1], .note, at: 0.08); glyph([1], nil, at: 1.2)
        case .timer:
            // Ледяной прищур, кольцо таймера вокруг правого глаза; изредка косится на него.
            if place == .wing { lay(.ring) }
            tone(.focus); lids(0.28, tilt: 0.14); blinkMul = 1.6
            at(0.28) { $0.S.ringA.to(1) }
            flags["glance"] = T + Double.random(in: 30...60)
        case .breakTime:
            tone(.joy); lids(0.62, 38, 11)
            at(1.0) { b in b.lids(0, 70, 11); b.smile(0.9) }
            at(2.2) { $0.smile(0) }
        case .timeUp:
            // Глаза сжимаются → круги и капля-подбородок с «о», дрожь колокольчика, «!!», потом месяцы и искры.
            tone(.joy); smile(0.2)
            at(0.65) { b in b.size(8, 8.5) }
            at(0.95) { b in
                b.size(10.5, 11.5, 420, 14); b.kick(\.L.y, -30); b.kick(\.R.y, -30)
                if b.place == .wing { b.S.chin.to(13, 240, 13); b.S.mA.to(1); b.S.mo.to(1); b.S.mw.to(4) }
                b.sh0 = b.T
            }
            glyph([0, 1], .bang, at: 1.8); glyph([0, 1], nil, at: 2.7)
            at(2.8) { b in
                let (w, h) = b.stdSize
                b.size(w, h); b.smile(0.95); b.S.mo.to(0); b.S.mc.to(3)
                if b.place == .wing { b.S.chin.to(10) }
                b.sparks(6)
            }
            at(4.0) { b in b.S.chin.to(b.baseChin); b.S.mA.to(0) }
        case .meet:
            // Встреча скоро: один вежливый стук и «!».
            knock()
            glyph([1], .bang, at: 0.3); glyph([1], nil, at: 1.5)
            at(1.6) { $0.smile(0.9) }
        case .think:
            // Лавандовые глаза смотрят вверх и описывают маленький круг за 3,6 с; правый прищурен.
            tone(.think); lids(0.3, tilt: 0.24, sides: [1])
        case .wait:
            // Коралловые домики смотрят на тебя, три «тук-тука», правый глаз — «?»; дальше стук раз в 45–60 с.
            tone(.urgent); lids(0.36, tilt: -0.45); S.L.rot.to(-8); S.R.rot.to(8)
            gazeT = CGPoint(x: -0.5, y: 1.6)
            at(0.5) { $0.knock() }; at(2.9) { $0.knock() }; at(5.3) { $0.knock() }
            glyph([1], .question, at: 0.95)
            nextKnock = T + 5.3 + (manual == .wait ? 8 : Double.random(in: 45...60))
        case .agentDone:
            tone(.ok, rate: 12); kick(\.L.y, -45); kick(\.R.y, -45); sparks(4)
            glyph([0, 1], .check); glyph([0, 1], nil, at: 1.2)
            at(1.3) { $0.smile(0.9) }
            at(2.6) { $0.smile(0) }
        case .download:
            // Прогресс — кольцо вокруг правого глаза, левый на него поглядывает.
            if place == .wing { lay(.ring) }
            at(0.25) { $0.S.ringA.to(1) }
            gazeT = CGPoint(x: 1.8, y: 0.5)
        case .downloadDone:
            if place == .wing { lay(.ring) }
            S.ringA.to(1); ring = 0.55; flags["dl"] = T
            gazeT = CGPoint(x: 1.8, y: 0.5)
            at(0.5) { b in b.gazeT = nil; b.S.ringA.to(0); b.tone(.ok, rate: 12); b.kick(\.L.y, -45); b.kick(\.R.y, -45); b.sparks(4) }
            glyph([0, 1], .check, at: 0.5); glyph([0, 1], nil, at: 1.7)
            at(1.8) { $0.smile(0.9) }
            at(3.0) { $0.smile(0) }
        case .drag where place == .shelf:
            // В полке: смотрит на файл и открывает рот «о» — сейчас поймает.
            size(w * 1.1, h * 1.08); gazeT = CGPoint(x: -2.6, y: 1.2)
            S.mA.to(1); S.mo.to(0.9); S.mw.to(6)
        case .shelf where place == .shelf:
            // В полке: две капли-ручки тянутся к брошенному файлу, хватают, тянут к себе — и Миг его глотает.
            size(w * 1.1, h * 1.08); gazeT = CGPoint(x: -2.6, y: 1.2)
            S.mA.to(1); S.mo.to(0.9); S.mw.to(6)
            fileAt = T
            at(0.15) { $0.S.arm.to(1, 140, 15) }
            at(0.6) { b in b.S.arm.to(0, 60, 12); b.gazeT = CGPoint(x: -1.2, y: 1.6) }
            at(1.3) { b in
                b.S.mo.to(0); b.S.mc.to(3); b.kick(\.L.y, 35); b.kick(\.R.y, 35)
                b.size(w, h); b.smile(0.9); b.gazeT = nil; b.sparks(3)
            }
            at(1.8) { $0.S.mA.to(0) }
            at(2.4) { $0.smile(0) }
        case .drag:
            // Файл тащат к острову: следит за ним, выпускает каплю-подбородок с «о».
            size(w * 1.14, h * 1.15); gazeT = CGPoint(x: -1.5, y: 2.2)
            S.chin.to(max(baseChin, 18), 200, 13); S.mA.to(1); S.mo.to(0.85); S.mw.to(4.5)
        case .shelf:
            // Капля-подбородок «глотает» файл.
            size(w * 1.14, h * 1.15); fileAt = T
            S.chin.to(max(baseChin, 18) + (place == .under ? 6 : 0), 200, 13); S.mA.to(1); S.mo.to(0.85); S.mw.to(4.5)
            at(1.0) { b in
                b.S.chin.to(b.baseChin, 320, 16); b.S.mo.to(0); b.S.mA.to(0)
                let (w, h) = b.stdSize
                b.size(w, h); b.smile(0.9); b.kick(\.L.y, 30); b.kick(\.R.y, 30)
            }
            at(2.4) { $0.smile(0) }
        case .charge:
            at(0.42) { $0.size(8 * w / 7, 9 * h / 13) }
            at(0.56) { b in b.tone(.ok, rate: 12); b.kick(\.L.x, -60); b.kick(\.R.x, 60); b.sparks(4) }
            glyph([0, 1], .bolt, at: 0.56); glyph([0, 1], nil, at: 1.45)
            at(1.53) { b in b.size(w, h); b.smile(0.92) }
            at(2.9) { b in b.tone(.idle, rate: 3); b.smile(0); b.lids(0) }
        case .low20, .low:
            // Тусклый янтарь, тяжёлые веки, взгляд вниз; два вздоха — и тихо.
            let deep = m == .low
            tone(.low, rate: 2); size(w * 0.94, h * 0.88); lids(deep ? 0.42 : 0.32, tilt: -0.4)
            gazeT = CGPoint(x: -0.5, y: 1.6); blinkOK = false
            for d in [0.6, 2.0] {
                at(d) { b in
                    b.lids(0.8, 38, 12)
                    b.at(0.95) { b in b.lids(deep ? 0.45 : 0.36, 48, 12) }
                }
            }
        case .full:
            tone(.joy); smile(0.95); sparks(1)
            at(1.6) { $0.smile(0) }
        case .awake:
            size(w * 1.06, h * 1.12); blinkMul = 2
        case .notif:
            // Косится на уведомление, глаз на миг «!», кивок.
            at(0.6) { $0.gazeT = CGPoint(x: 2.4, y: -0.6) }
            glyph([1], .bang, at: 0.7); glyph([1], nil, at: 1.5)
            at(1.0) { $0.nod0 = $0.T }
            at(1.9) { $0.smile(0.9) }
            at(2.8) { b in b.gazeT = nil; b.smile(0) }
        case .nod:
            nod0 = T; smile(0.9)
            at(1.0) { $0.smile(0) }
        case .volume:
            break
        case .pods:
            // Наушники: дужка опускается над глазами, оба смотрят к краю и улыбаются месяцами.
            gazeT = CGPoint(x: 2.4, y: 0); smile(0.9)
            at(0.12) { $0.S.ph.to(1) }
            at(2.35) { b in b.S.ph.to(0); b.gazeT = nil; b.smile(0) }
        case .night:
            // Глаза медленно закрываются в лиловые полумесяцы, раз в 10 с — маленькое «z».
            tone(.night, rate: 1.5); lids(0.78, 40, 13); blinkOK = false
            nextZ = T + 1.5
        case .away:
            // Долго без дела: сонный — тяжёлые веки, редкое «z».
            lids(0.6, 40, 13); eyes { $0.a.to(0.8) }; blinkOK = false
            nextZ = T + 4
        case .wake:
            // Веки приоткрываются и слипаются, потом глаза тянутся вверх, дрожь, двойное моргание, оглядывание.
            S.L.lid.snap(0.82); S.R.lid.snap(0.82); col = Tone.night.rgb; tone(.night); blinkOK = false
            at(0.35) { $0.lids(0.5, 60, 14) }
            at(0.85) { $0.lids(0.84, 120, 16) }
            at(1.25) { b in b.lids(0, 300, 12); b.size(w * 0.82, h * 1.35, 300, 12); b.tone(.idle, rate: 5); b.kick(\.L.y, -30); b.kick(\.R.y, -30) }
            at(1.6) { b in b.size(w, h); b.sh0 = b.T }
            at(2.1) { b in b.blink(); b.blink(0.18); b.blinkOK = true }
            at(2.6) { $0.gazeT = CGPoint(x: -2.2, y: 0) }
            at(3.1) { $0.gazeT = CGPoint(x: 2.2, y: 0) }
            at(3.6) { b in b.gazeT = nil; b.smile(0.9) }
        case .micOff:
            // Микрофон выключен: под глазами молния, веки чуть опущены, моргает реже.
            lids(0.3, tilt: 0.04); blinkMul = 1.4
        case .error:
            // Вздрагивает «нет-нет», красные домики; потом цвет уходит, виноватый взгляд вниз.
            tone(.err, rate: 14); lids(0.36, tilt: -0.42); S.L.rot.to(-6); S.R.rot.to(6); sh0 = T
            at(0.9) { b in
                b.gazeT = CGPoint(x: -0.8, y: 1.8); b.tone(.idle, rate: 2); b.lids(0.36, tilt: -0.3); b.S.L.rot.to(-3); b.S.R.rot.to(3)
            }
        }
    }

    private func kick(_ k: WritableKeyPath<Rig, Spring>, _ v: CGFloat) { if !calm { S[keyPath: k].vel += v * A } }

    // MARK: Кадр

    func step(to date: Date) {
        // Часы идут по настоящему времени (до 1 с за кадр — после паузы не прыгаем далеко);
        // пружины шагают мелкими подшагами ниже.
        // В покое кадры редкие (до 3 с) — потолок шага не меньше заказанного промежутка.
        let dt: Double = last.map { min(max(1, restCap), max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        T += dt
        tt += dt
        runQueue()
        zip.step(T)
        if let end = reactionEnd, T >= end {
            reactionEnd = nil
            if let m = manual { if Self.duration(m) != nil { enter(m) } } else { enter(base) }
        }
        O = Off()
        tick()
        idleActs()
        autoBlink()
        applySlot()
        let g = gaze()
        S.gx.to(g.x); S.gy.to(g.y)
        let n = max(1, Int((dt * 240).rounded(.up)))
        let h = CGFloat(dt) / CGFloat(n)
        for _ in 0..<n { for k in Rig.all { S[keyPath: k].step(h, calm: calm) } }
        col = col.mix(colT, min(1, CGFloat(dt) * colRate))
        blinks.removeAll { T - $0.t > 0.3 }
        stepParticles(CGFloat(min(dt, 0.1)))  // частицы — не больше 0,1 с за кадр
        ambient()
        let settled = Rig.all.allSatisfy { S[keyPath: $0].settled }
        let colorDone = abs(col.r - colT.r) + abs(col.g - colT.g) + abs(col.b - colT.b) < 0.004
        // «z» медленно всплывают (6 pt/с) — им хватает 12 кадров; искры — настоящее движение.
        let sparks = particles.contains { $0.kind != .zee }
        let zees = particles.contains { $0.kind == .zee }
        // Подготовка к морганию — только если моргать сейчас можно (во сне и в отлучке nextBlink не сдвигается).
        let blinkSoon = blinkOK && slot != .tuck && T > nextBlink - 0.2
        let quick = reactionEnd != nil || !queue.isEmpty || !settled || sparks || fileAt != nil || !colorDone
            || !blinks.isEmpty || blinkSoon || T > nextKnock - 0.4
            || (mood == .idle && T > nextAct - 0.4) || mood == .music || T - sh0 < 1.3 || T - kn < 0.6 || T - nod0 < 0.7 || zip.moving
        // Агент думает — взгляд по медленному кругу (1,5 pt за 3,6 с): после входа в состояние хватает 15 кадров.
        let gentle = mood == .think && !calm
        let slowThink = gentle && tt > 1.2 && reactionEnd == nil && queue.isEmpty
        // 60 к/с — только настоящие движения; пружины после них, ожидание моргания,
        // музыка и раздумье — ровные, глаз не различит на 30 и 60 кадрах.
        let lively60 = reactionEnd != nil || !queue.isEmpty || sparks || fileAt != nil || zip.moving
            || T - sh0 < 1.3 || T - kn < 0.6 || T - nod0 < 0.7
        // Одно моргание в покое — короткое движение век: 30 кадров.
        // Только веки: никакого настоящего движения, все пружины, кроме век, осели.
        let lidKeys: [WritableKeyPath<Rig, Spring>] = [\Rig.L.lid, \Rig.R.lid]
        let restSettled = Rig.all.allSatisfy { lidKeys.contains($0) || S[keyPath: $0].settled }
        let blinkOnly = !blinks.isEmpty && !lively60 && restSettled
        var want: Double = quick && lively60 ? 1.0 / 60 : slowThink ? 1.0 / 15 : quick ? 1.0 / 30 : gentle ? 1.0 / 15 : zees ? 1.0 / 12 : 0.25
        if blinkOnly, want < 1.0 / 30 { want = 1.0 / 30 }
        // Покой без движения: кадр нужен только к ближайшему событию (моргание, микродействие, «z», проверка фона).
        if want >= 0.25, manual == nil, place != .hidden, mood == .idle || mood == .away || mood == .night || mood == .micOff {
            var next = ambientAt - T
            if blinkOK, slot != .tuck { next = min(next, nextBlink - 0.2 - T) }
            if mood == .idle, place == .wing { next = min(next, nextAct - 0.4 - T) }
            if mood == .night || mood == .away { next = min(next, nextZ - T) }
            want = mascotRestInterval(current: interval, untilEvent: next)
        }
        let wantI = want
        restCap = want * 1.5
        if interval != wantI { DispatchQueue.main.async { [weak self] in if self?.interval != wantI { self?.interval = wantI } } }
        let gone = place == .hidden && S.face.t < 0.01 && S.face.v < 0.01
        if vanished != gone { DispatchQueue.main.async { [weak self] in if self?.vanished != gone { self?.vanished = gone } } }
    }

    private func bump(_ x: Double, _ len: Double) -> CGFloat { x < 0 || x > len ? 0 : CGFloat(sin(.pi * x / len)) }

    private func tick() {
        let a = A
        switch mood {
        case .music, .next:
            let lv = levels()
            let k = a * (T < lively ? 1 : 0.5)
            O.dy = [-2.2 * lv.0 * k, -2.2 * lv.1 * k]
            O.hs = [1 + 0.22 * lv.0 * k, 1 + 0.22 * lv.1 * k]
            O.sc = [1 - 0.04 * lv.0 * k, 1 - 0.04 * lv.1 * k]
            let r = 5 * CGFloat(sin((T - beat0) / (60.0 / 112) * .pi)) * k
            O.rot = [r, r]
        case .timer:
            if manual == .timer {
                ring = CGFloat(1 - (tt / 30).truncatingRemainder(dividingBy: 1))
            } else if let p = timerProgress?() {
                ring = CGFloat(max(0, 1 - p))
            }
            if let g = flags["glance"], T > g {
                gazeT = CGPoint(x: 1.8, y: 0.6)
                flags["glance"] = T + (manual == .timer ? 8 : Double.random(in: 30...60))
                at(1.2) { $0.gazeT = nil }
            }
        case .download:
            if manual == .download {
                ring = CGFloat(0.05 + (tt / 4).truncatingRemainder(dividingBy: 0.95))
            } else {
                ring = CGFloat(downloadProgress?() ?? 0.3)
            }
        case .downloadDone:
            if let d0 = flags["dl"] { ring = min(1, 0.55 + CGFloat((T - d0) / 0.5) * 0.45) }
        case .timeUp:
            let x = T - sh0
            if x >= 0, x < 1.2 {
                let w = CGFloat(sin(x * 2 * .pi * 6.5) * exp(-x * 3)) * a
                O.dx = [1.6 * w, 1.6 * w]; O.rot = [9 * w, 9 * w]
            }
        case .wake:
            let x = T - sh0
            if x >= 0, x < 0.5 {
                let s = CGFloat(sin(x * 2 * .pi * 11) * exp(-x * 5)) * a
                O.dx = [1.8 * s, 1.8 * s]; O.rot = [10 * s, 10 * s]
            }
        case .error:
            let x = T - sh0
            if x >= 0, x < 0.7 {
                let s = CGFloat(sin(x * 2 * .pi * 8) * exp(-x * 4.5)) * a
                O.dx = [2.4 * s, 2.4 * s]
            }
        case .wait, .meet:
            if T > nextKnock {
                knock()
                nextKnock = T + (manual == .wait ? 8 : Double.random(in: 45...60))
            }
            let x = T - kn, k = (bump(x, 0.22) + bump(x - 0.25, 0.22)) * a
            O.dy = [1.2 * k, 1.2 * k]; O.hs = [1 + 0.06 * k, 1 + 0.06 * k]
        case .notif, .nod, .micOff:
            let x = T - nod0
            if x >= 0, x < 0.65 {
                let y = 2.2 * CGFloat(sin(x / 0.65 * .pi * 2) * exp(-x / 0.32)) * a
                O.dy = [y, y]
            }
        case .volume:
            // Глаза на миг вытягиваются вверх или вниз в такт уровню.
            let v = CGFloat(manual == .volume ? 0.5 + 0.45 * sin(tt * 4) : (lastSnap.volume ?? 0.5))
            O.hs = [0.75 + 0.5 * v, 0.75 + 0.5 * v]
            O.dy = [(0.5 - v) * 3, (0.5 - v) * 3]
        case .night, .away:
            if T > nextZ {
                zee()
                nextZ = T + (mood == .night ? 10 : 14) * (manual != nil ? 0.4 : 1)
            }
        default:
            break
        }
        if fileAt.map({ T - $0 > (place == .shelf ? 1.6 : 1.2) }) == true { fileAt = nil }
    }

    /// Взгляд на кадр: круг агента, цель сценки или прямо.
    private func gaze() -> CGPoint {
        if mood == .think, !calm {
            let a = min(1, A + 0.15), q = CGFloat(tt / 3.6 * 2 * .pi)
            return CGPoint(x: 1.5 * cos(q) * a, y: -1.3 + 1 * sin(q) * a)
        }
        if mood == .think { return CGPoint(x: 0, y: -1.3) }
        if let f = file(), mood == .shelf {
            let fx = f.0.x - (S.L.x.v + S.R.x.v) / 2, fy = f.0.y - (S.L.y.v + S.R.y.v) / 2, d = max(1, hypot(fx, fy)), q = min(1, d / 150)
            return CGPoint(x: fx / d * 3 * q, y: fy / d * 2.6 * q)
        }
        return gazeT ?? .zero
    }

    /// Уровни (бас, середина): живые, если есть перехват звука, иначе ритм 112 уд/мин.
    private func levels() -> (CGFloat, CGFloat) {
        if let a = audio?() { return a }
        let per = 60.0 / 112, ph = (T - beat0) / per
        guard ph >= 0 else { return (0, 0) }
        let n = floor(ph), f = ph - n
        let kick = exp(-f * 7) * (Int(n) % 4 == 0 ? 1 : 0.75), snare = Int(n) % 2 == 1 ? exp(-f * 9) * 0.8 : 0
        let hat = 0.22 + 0.18 * sin(T * 1000 / 97) * sin(T * 1000 / 53)
        return (CGFloat(min(1, max(0, kick * 0.9 + hat * 0.2))), CGFloat(min(1, max(0, snare * 0.85 + hat * 0.6))))
    }

    private func autoBlink() {
        guard blinkOK, slot != .tuck, T > nextBlink else { return }
        blink()
        if Double.random(in: 0...1) < 0.2 { blink(0.19) }
        nextBlink = T + Double.random(in: 6...12) * fq * blinkMul * (manual != nil ? 0.5 : 1)
    }

    // MARK: Микродействия в покое

    /// Раз в 45–120 с одно: взгляд на тебя, медленное моргание, «прятки» за камеру; «нырок» в соседнее крыло — не чаще раза в 5–10 мин.
    private func idleActs() {
        guard mood == .idle, place == .wing, reactionEnd == nil, manual == nil || manual == .idle, T >= nextAct else { return }
        nextAct = T + (manual == .idle ? 4.5 : Double.random(in: 45...120) * fq)
        let seq = ["glance", "slow", "hide", "glance", "dive"]
        var a = seq[actIdx % seq.count]
        actIdx += 1
        if a == "dive", manual == nil, !lastSnap.sideFree || T - lastDive < Double.random(in: 300...600) { a = "slow" }
        if a == "dive" || a == "hide", !lively_ { a = "slow" }
        let (w, h) = stdSize
        switch a {
        case "glance":
            gazeT = CGPoint(x: -2, y: 1.4)
            at(1.2) { b in b.gazeT = nil; b.blink() }
        case "hide":
            size(7, 9.5)
            at(0.12) { $0.lay(.tuck, k: 120, d: 14) }
            at(1.15) { b in b.lay(.rest, k: 140, d: 11); b.size(w, h); b.blink(0.38) }
        case "dive":
            lastDive = T
            size(7.2, 9)
            at(0.16) { b in b.size(w, h); b.lay(.leftWing, k: 95, d: 13.5) }
            at(1.5) { $0.gazeT = CGPoint(x: 2.2, y: 0.4) }
            at(2.3) { b in b.gazeT = CGPoint(x: -0.8, y: 1.4); b.blink() }
            at(3.3) { b in b.gazeT = nil; b.lay(.rest, k: 95, d: 13.5) }
        default:
            lids(0.62, 38, 11)
            at(1.0) { $0.lids(0, 70, 11) }
        }
    }

    private func stepParticles(_ dt: CGFloat) {
        for i in particles.indices {
            particles[i].life += dt
            particles[i].vy += particles[i].ay * dt
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
            particles[i].r += particles[i].vr * dt
        }
        particles.removeAll { $0.life >= $0.max }
    }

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

    // MARK: Поза

    /// Файл, который капля-подбородок «глотает»: где, масштаб, прозрачность.
    /// Где лежит брошенный в полку файл (от дома Мига) и куда тянутся ручки.
    static let shelfDrop = CGPoint(x: -56, y: 14)
    static let armBase = [CGPoint(x: -4, y: 11), CGPoint(x: 4, y: 11)]

    func file() -> (CGPoint, CGFloat, CGFloat)? {
        if place == .shelf {
            // Лежит, пока ручки не схватят; потом едет на их кончиках и исчезает во рту.
            guard let a = fileAt.map({ T - $0 }), a < 1.5 else { return nil }
            let start = Self.shelfDrop
            if a < 0.6 { return (start, 1, min(1, CGFloat(a) / 0.12)) }
            let k = BlikGeometry.clamp(S.arm.v, 0, 1)
            let base = CGPoint(x: 0, y: 12)
            let p = CGPoint(x: base.x + (start.x - base.x) * k, y: base.y + (start.y - base.y) * k)
            return (p, 0.35 + 0.65 * k, k > 0.06 ? 1 : k / 0.06)
        }
        guard let a = fileAt.map({ T - $0 }), a < 1.1 else { return nil }
        let e = CGFloat(1 - pow(1 - min(1, a / 0.9), 3))
        let top = edge + max(0, S.chin.v) * 0.5
        let p = CGPoint(x: center + 30 * (1 - e), y: top + 50 * (1 - e) - sin(e * .pi) * 6)
        let fade = a > 0.85 ? CGFloat(max(0, 1 - (a - 0.85) / 0.25)) : 1
        return (p, 1 - 0.6 * e, fade * min(1, CGFloat(a) / 0.12))
    }

    /// Высота капли-подбородка сейчас.
    var chinHeight: CGFloat { max(0, S.chin.v) }

    func frame() -> MigFrame {
        var f = MigFrame()
        f.color = col
        f.face = S.face.v
        f.center = center
        f.edge = edge
        f.chin = chinHeight
        f.inChin = slot == .chin
        f.ring = ring
        f.ringAlpha = S.ringA.v
        f.mouthW = S.mw.v; f.mouthC = S.mc.v; f.mouthO = S.mo.v; f.mouthA = S.mA.v
        f.phones = S.ph.v
        f.zip = zip.value
        f.arm = BlikGeometry.clamp(S.arm.v, 0, 1.1)
        f.armTarget = Self.shelfDrop
        if place == .shelf { f.mouthAt = CGPoint(x: 0, y: 15) }
        f.particles = particles
        f.file = file()
        for (i, e) in [S.L, S.R].enumerated() {
            let bl = blinkAmt(i)
            let st = calm ? 0 : min(0.7, abs(e.x.vel) / 650)
            let w = max(0.5, e.w.v * O.sc[i]), h = max(0.6, e.h.v * O.sc[i] * O.hs[i]), pp = e.pop.v
            var d = MigEyeDraw()
            d.side = i == 0 ? 1 : -1
            d.w = w; d.h = h
            d.sx = (1 + st) * (1 + 0.16 * bl) * pp
            d.sy = (1 - st * 0.45) * (1 - 0.9 * bl) * pp
            d.x = e.x.v + S.gx.v + O.dx[i]
            d.y = e.y.v + S.gy.v + O.dy[i] + bl * h * 0.12
            d.rot = e.rot.v + O.rot[i]
            d.lid = e.lid.v; d.tilt = e.tilt.v; d.smile = e.sm.v
            d.alpha = BlikGeometry.clamp(e.a.v, 0, 1)
            d.glyph = glyphs[i]
            f.eyes.append(d)
        }
        return f
    }
}

// MARK: - Холст

struct MigCanvas: View {
    let brain: MigBrain
    let size: CGSize
    let home: CGPoint
    var paused = false
    /// Остров не на активном экране — кадр стоит, пока его не оживят.
    var frozen = false

    var body: some View {
        TimelineView(.animation(minimumInterval: brain.interval, paused: frozen || (paused && (brain.interval >= 0.25 || brain.vanished)))) { tl in
            Canvas { ctx, _ in
                brain.step(to: tl.date)
                var c = ctx
                c.translateBy(x: home.x, y: home.y)
                if brain.mirrored { c.scaleBy(x: -1, y: 1) }
                MigPainter.draw(brain.frame(), mirrored: brain.mirrored, in: c)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - Самопроверка

/// Раскадровка всех состояний Мига в PNG: остров ×4, пять моментов на состояние.
enum MigRender {
    static func sheet(to dir: URL, calm: Bool = false, left: Bool = false) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let k: CGFloat = 4
        let cell = CGSize(width: 75 * k, height: 62 * k)
        let moments: [Double] = [0.3, 0.9, 1.6, 2.4, 3.2]
        for m in BulkMood.allCases {
            let b = MigBrain()
            b.calm = calm
            b.mirrored = left
            b.edge = 16
            b.center = -30
            b.preview(m)
            var date = Date(timeIntervalSinceReferenceDate: 1000)
            b.step(to: date)
            var sim = 0.0
            var images: [NSImage] = []
            for target in moments {
                while sim < target { date += 1.0 / 120; sim += 1.0 / 120; b.step(to: date) }
                let f = b.frame()
                let view = Canvas { ctx0, size in
                    var ctx = ctx0
                    ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x24283A)))
                    let home = CGPoint(x: size.width * (left ? 0.3 : 0.7), y: 16 * k)
                    ctx.fill(Path(roundedRect: CGRect(x: left ? home.x - 23 * k : home.x - 260 * k, y: -20, width: 283 * k, height: 32 * k + 20),
                                  cornerRadius: 12 * k), with: .color(.black))
                    var c = ctx
                    c.translateBy(x: home.x, y: home.y)
                    c.scaleBy(x: k, y: k)
                    if left { c.scaleBy(x: -1, y: 1) }
                    MigPainter.draw(f, mirrored: left, in: c)
                }
                .frame(width: cell.width, height: cell.height)
                .overlay(alignment: .bottomLeading) {
                    Text(images.isEmpty ? m.title : String(format: "%.2f с", target))
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).padding(8)
                }
                let r = ImageRenderer(content: view)
                r.scale = 1
                if let img = r.nsImage { images.append(img) }
            }
            let strip = HStack(spacing: 0) { ForEach(0..<images.count, id: \.self) { Image(nsImage: images[$0]) } }
            let r = ImageRenderer(content: strip)
            r.scale = 1
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(m.rawValue).png"))
            }
        }
    }
}
