import AppKit
import Core
import SwiftUI

/// Мозг Блика: те же события острова, что у Булька (`BulkSnapshot`, `BulkMood`), но своё тело —
/// пилюля света, козырёк и искорка. Пружины шагаются по тем же часам, что и сценарные «удары».
@Observable final class BlikBrain: MascotBrain {
    nonisolated deinit {}
    /// Интервал кадров: 1/60 — реакция, 1/30 — мягкие петли (сон, раздумье), 0,25 — покой.
    private(set) var interval: Double = 1.0 / 60
    /// Спрятан и прозрачность дошла до нуля: холст пуст, кадры можно не считать.
    private(set) var vanished = false

    /// Точек на единицу персонажа: в крыле тело 27 × 13,5 pt.
    static let unit: CGFloat = 0.9

    typealias Spring = BulkBrain.Spring

    struct Rig {
        var x = Spring(0, 190, 17), y = Spring(2.5, 190, 17), sc = Spring(1, 150, 17), mo = Spring(1, 200, 28)
        var sx = Spring(1, 330, 10), sy = Spring(1, 330, 10), rot = Spring(0, 190, 13)
        var lx = Spring(0, 240, 24), ly = Spring(0, 240, 24), lid = Spring(1, 900, 48)
        var glow = Spring(1, 120, 14), br = Spring(1, 60, 14)
        var gx = Spring(11, 260, 19), gy = Spring(-14, 260, 19), gs = Spring(0.7, 260, 15)
        var vy = Spring(0, 240, 13), vb = Spring(0.8, 220, 12), vw = Spring(18, 220, 14), vr = Spring(0, 200, 11)
        var vox = Spring(0, 170, 9), voy = Spring(0, 170, 9)
        var eq = Spring(0, 160, 18), spl = Spring(0, 200, 16), ck = Spring(0, 200, 16)
        var pm = Spring(0, 160, 20), pr = Spring(1, 120, 18), rays = Spring(0, 160, 16), q = Spring(0, 200, 16), ph = Spring(0, 190, 15)

        static let all: [WritableKeyPath<Rig, Spring>] = [\.x, \.y, \.sc, \.mo, \.sx, \.sy, \.rot, \.lx, \.ly, \.lid, \.glow, \.br,
                                                         \.gx, \.gy, \.gs, \.vy, \.vb, \.vw, \.vr, \.vox, \.voy,
                                                         \.eq, \.spl, \.ck, \.pm, \.pr, \.rays, \.q, \.ph]
    }

    @ObservationIgnored var S = Rig()

    /// Где искорка: на кончике козырька, отдыхает, кружит, машет, показывает, держит файл.
    enum SparkMode { case dock, rest, orbit, halo, wave, point, hold, circ }

    struct Particle { var x, y, vx, vy, r, life, max, g: CGFloat; var color: BlikRGB }
    struct Zee { var x, y, vx, life, max: CGFloat }

    // MARK: Состояние

    @ObservationIgnored private(set) var mood: BulkMood = .idle
    @ObservationIgnored private var base: BulkMood = .idle
    @ObservationIgnored private var reactionEnd: Double?
    @ObservationIgnored private var place: BulkPlace = .wing
    @ObservationIgnored private var eye: BlikEye = .open
    @ObservationIgnored private var mouth: BlikMouth = .smile
    @ObservationIgnored private var lidMax: CGFloat = 1
    @ObservationIgnored private var blinkOK = true
    @ObservationIgnored private var col = BlikTone.amber.rgb
    @ObservationIgnored private var colT = BlikTone.amber.rgb
    @ObservationIgnored private var sparkMode: SparkMode = .dock
    @ObservationIgnored private var sparkA: CGFloat = 0
    @ObservationIgnored private var sparkSpd: CGFloat = 1.1
    @ObservationIgnored private var sparkMul: CGFloat = 1
    @ObservationIgnored private var sparkFront = true
    @ObservationIgnored private var sparkWobble = true
    /// Куда показывает искорка — от точки покоя тела, pt.
    @ObservationIgnored private var sparkPoint = CGPoint.zero
    @ObservationIgnored private var lookSpark = false
    @ObservationIgnored private var bobA: CGFloat = 1
    @ObservationIgnored private var bobF: CGFloat = 0.4
    @ObservationIgnored private var bobLive: CGFloat = 0
    @ObservationIgnored private var pulse: CGFloat = 0
    @ObservationIgnored private var band: CGFloat = -1
    @ObservationIgnored private var lv: [CGFloat] = [0.5, 0.5, 0.5, 0.5]
    @ObservationIgnored private var tdx: CGFloat = -1
    @ObservationIgnored private var tdy: CGFloat = 0
    @ObservationIgnored private(set) var particles: [Particle] = []
    @ObservationIgnored private(set) var zees: [Zee] = []
    @ObservationIgnored private var fileAt: Double?
    @ObservationIgnored private var calmWait = false
    @ObservationIgnored private var knocks = 0
    @ObservationIgnored private var fast = true
    @ObservationIgnored private var flags: [String: Double] = [:]
    /// Молния на рту (микрофон выключен).
    @ObservationIgnored private var zip = MicZip()

    /// Расстояние от центра острова в крыле до его нижнего края, pt.
    @ObservationIgnored var edge: CGFloat = 16
    @ObservationIgnored var mirrored = false
    @ObservationIgnored var calm = false
    @ObservationIgnored var amp: CGFloat = 1
    /// Четыре полоски эквалайзера из живого звука; nil — имитация.
    @ObservationIgnored var bars: (() -> [CGFloat]?)?
    @ObservationIgnored var timerProgress: (() -> Double?)?
    @ObservationIgnored var downloadProgress: (() -> Double?)?
    @ObservationIgnored var manual: BulkMood?
    @ObservationIgnored private var ambientAt: Double = 0
    @ObservationIgnored private var away = false

    // MARK: Часы и очередь

    @ObservationIgnored private var T: Double = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var tt: Double = 0
    @ObservationIgnored private var token = 0
    private struct Beat { let t: Double; let tok: Int?; let fn: (BlikBrain) -> Void }
    @ObservationIgnored private var queue: [Beat] = []
    @ObservationIgnored private var blinkT: Double = 2.5
    @ObservationIgnored private var lastSnap = BulkSnapshot()
    @ObservationIgnored private var nextScene: Double = 25
    @ObservationIgnored private var lastScene = -1
    @ObservationIgnored private let log = Log.logger("Blik")

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.react(.wake) }
        }
    }

    var now: Double { T }

    private func at(_ sec: Double, _ fn: @escaping (BlikBrain) -> Void) { queue.append(Beat(t: T + sec, tok: token, fn: fn)) }
    private func atG(_ sec: Double, _ fn: @escaping (BlikBrain) -> Void) { queue.append(Beat(t: T + sec, tok: nil, fn: fn)) }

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

    private var lively: Bool { !calm && amp >= 0.5 }

    private func emit(_ x: CGFloat, _ y: CGFloat, _ vx: CGFloat, _ vy: CGFloat, r: CGFloat, _ c: BlikRGB, life: CGFloat, g: CGFloat = 0) {
        guard lively else { return }
        if particles.count >= 90 { particles.removeFirst() }
        particles.append(Particle(x: x, y: y, vx: vx, vy: vy, r: r, life: life, max: life, g: g, color: c))
    }

    private func burst(_ n: Int, _ c: BlikRGB, speed: CGFloat, r: CGFloat, g: CGFloat = 0, at p: CGPoint? = nil) {
        let o = p ?? CGPoint(x: S.x.v, y: S.y.v)
        for _ in 0..<n {
            let a = CGFloat.random(in: 0..<(2 * .pi)), s = speed * CGFloat.random(in: 0.45...1.15)
            emit(o.x, o.y, cos(a) * s, sin(a) * s * 0.6, r: r * CGFloat.random(in: 0.6...1.3), c, life: CGFloat.random(in: 0.5...0.95), g: g)
        }
    }

    private func zee() {
        guard lively else { return }
        zees.append(Zee(x: S.x.v + 9, y: S.y.v - 2, vx: 4.5, life: 2.4, max: 2.4))
    }

    private func tone(_ t: BlikTone) { colT = t.rgb }

    /// Меняет лицо через короткое моргание — смена выражения не «щёлкает».
    private func face(_ e: BlikEye?, _ m: BlikMouth?) {
        let change = e != nil && e != eye
        let apply: (BlikBrain) -> Void = { b in
            if let e { b.eye = e }
            if let m { b.mouth = m }
            b.S.lid.t = b.lidMax
        }
        if change, !calm { S.lid.t = 0; at(0.075, apply) } else { apply(self) }
    }

    private func blink() {
        S.lid.t = 0
        atG(0.095) { $0.S.lid.t = $0.lidMax }
    }

    /// Точка покоя тела: в крыле — чуть ниже середины острова, под островом — свисает с его края.
    private var homeY: CGFloat { place == .under ? edge + 11 : 2.5 }
    private func home() { S.x.t = 0; S.y.t = homeY }

    private func spark(_ m: SparkMode, at p: CGPoint = .zero) {
        sparkMode = m
        sparkPoint = p
        if m == .orbit || m == .halo { sparkA = -.pi / 2 }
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

    /// Застегнул рот — короткий довольный кивок.
    private func zipNod() {
        guard !calm else { return }
        atG(MicZip.length + 0.02) { b in b.kick(\.y, 34); b.S.ly.t = 0.7 }
        atG(MicZip.length + 0.32) { $0.S.ly.t = 0 }
    }

    /// Вызывается из обновления острова — частоту меняем не посреди него.
    func nudge() { DispatchQueue.main.async { [weak self] in if let self, self.interval > 0.25 { self.interval = 0.25 } } }

    func react(_ m: BulkMood) {
        if mood == .wait, m.duration != nil, m != .agentDone { return }
        enter(m)
        interval = 1.0 / 60
    }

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
            S.mo.t = 0
        case .under:
            if was == .hidden { S.mo.snap(0); S.y.snap(edge + 3); S.x.snap(0) }
            S.mo.t = 1
            S.y.t = homeY
            kick(\.sy, 4); kick(\.sx, -3)
        case .wing, .shelf:
            if was == .hidden {
                // Выскакивает из-под камеры.
                S.mo.snap(0); S.x.snap(calm ? 0 : -14); S.y.snap(homeY); S.sx.snap(0.8); S.sy.snap(1.2)
                S.sx.t = 1; S.sy.t = 1
            }
            S.mo.t = 1
            home()
        }
    }

    // MARK: Вход в состояние

    /// Сколько длится реакция Блика; nil — фоновое состояние.
    static func duration(_ m: BulkMood) -> Double? {
        switch m {
        case .idle, .music, .timer, .think, .wait, .download, .night, .away, .micOff: nil
        case .hover: 1.9
        case .pause: 1.4
        case .next: 1.0
        case .breakTime: 2.4
        case .timeUp: 3.4
        case .meet: 2.6
        case .agentDone: 2.6
        case .downloadDone: 3.0
        case .drag: 1.6
        case .shelf: 2.6
        case .charge: 3.0
        case .low20: 2.4
        case .low: 2.8
        case .full: 2.2
        case .awake: 2.6
        case .notif: 2.6
        case .nod: 1.2
        case .volume: 1.2
        case .pods: 2.8
        case .wake: 4.3
        case .error: 3.8
        }
    }

    private func enter(_ m: BulkMood) {
        log.debug("enter \(m.rawValue, privacy: .public) base=\(self.base.rawValue, privacy: .public)")
        token += 1
        mood = m
        tt = 0
        flags = [:]
        reactionEnd = Self.duration(m).map { T + $0 * (calm ? 0.8 : 1) }
        // Наклон после сальто — в пределы ±180°.
        S.rot.v = (S.rot.v + 180).truncatingRemainder(dividingBy: 360)
        if S.rot.v < 0 { S.rot.v += 360 }
        S.rot.v -= 180
        spark(.dock)
        sparkSpd = 1.1; sparkMul = 1; sparkWobble = true; lookSpark = false; calmWait = false; fileAt = nil
        home()
        S.sc.t = 1; S.sx.t = 1; S.sy.t = 1; S.rot.t = 0; S.lx.t = 0; S.ly.t = 0; S.glow.t = 1; S.br.t = 1
        S.vy.t = 0; S.vb.t = 0.8; S.vw.t = 18; S.vr.t = 0; S.eq.t = 0; S.spl.t = 0; S.ck.t = 0; S.pm.t = 0; S.pr.t = 1
        S.rays.t = 0; S.q.t = 0; S.ph.t = 0
        if place != .hidden { S.mo.t = 1 }
        lidMax = 1; blinkOK = true; bobA = 1; bobF = 0.4; band = -1
        tone(.amber)
        face(.open, .smile)
        switch m {
        case .idle:
            break
        case .hover:
            // Выскакивает навстречу курсору: козырёк подлетает аркой, искорка делает круг.
            kick(\.sx, -4); kick(\.sy, 4)
            at(0.2) { b in
                b.kick(\.sy, 7); b.kick(\.sx, -6); b.S.vy.t = -2.6; b.S.vb.t = 1.6; b.kick(\.voy, -40)
                b.S.glow.t = 1.35; b.tone(.hover); b.face(.wide, .o); b.S.lx.t = -1.2; b.S.ly.t = -0.8
                if b.lively { b.spark(.orbit); b.sparkSpd = 7 }
            }
            at(0.8) { b in b.face(.happy, .grin); b.spark(.dock); b.sparkSpd = 1.1 }
            at(1.7) { b in b.face(.open, .smile); b.S.vy.t = -1; b.S.vb.t = 0.8; b.S.lx.t = 0; b.S.ly.t = 0 }
        case .music:
            // Сам становится эквалайзером: козырёк рассыпается на четыре полоски.
            tone(.music); face(.happy, .smile); S.eq.t = 1; blinkOK = false
        case .pause:
            // Полоски собираются обратно в козырёк.
            tone(.music); S.eq.snap(max(S.eq.v, 0.6)); S.eq.t = 0; face(.wide, .o); kick(\.sy, 3)
            at(0.6) { b in b.tone(.amber); b.face(.open, .smile) }
        case .next:
            // Короткий росчерк в сторону свайпа.
            tone(.music); S.eq.t = 1; face(.happy, .grin)
            kick(\.x, -170); kick(\.sx, 4); kick(\.voy, -20)
            at(0.5) { b in b.face(.happy, .smile) }
        case .timer:
            // Козырёк опускается и становится полосой оставшегося времени.
            tone(.focus); face(.focus, .flat)
            S.vy.t = 1.3; S.vb.t = 0; S.vw.t = 21; S.pm.t = 1; bobA = 0
        case .breakTime:
            // Перерыв: тёплый янтарь, медленный зевок.
            S.sy.t = 1.12; S.sx.t = 0.92; S.vy.t = -3; S.vb.t = 2; face(.closed, .yawn); bobF = 0.2
            at(1.0) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.S.vy.t = 0; b.S.vb.t = 0.8; b.kick(\.sx, 4); b.kick(\.sy, -4)
                b.face(.happy, .smile)
            }
            at(1.9) { b in b.face(.open, .smile) }
        case .timeUp:
            // Три прыжка со звёздами в глазах, козырёк кувыркается.
            tone(.joy); face(.wide, .o); S.br.t = 1.3
            for i in 0..<3 {
                at(0.15 + Double(i) * 0.52) { b in
                    b.kick(\.sy, -7); b.kick(\.sx, 6)
                    b.at(0.095) { b in
                        b.kick(\.y, -70); b.kick(\.sy, 9); b.kick(\.sx, -8); b.kick(\.vr, (i % 2 == 1 ? 1 : -1) * 260); b.kick(\.voy, 40)
                        b.pulse = 1
                        b.burst(6, b.col.mix(.white, 0.5), speed: 55, r: 1.4)
                    }
                    if i == 1 { b.face(.star, .grin) }
                }
            }
            at(1.8) { b in b.S.br.t = 1; b.face(.happy, .grin); b.S.rays.t = 1 }
            at(2.9) { b in b.face(.open, .smile); b.S.rays.t = 0 }
        case .meet:
            // Встреча скоро: двойной кивок, искорка показывает на календарь в другом крыле.
            tone(.hover); face(.wide, .smile)
            kick(\.y, 45); S.ly.t = 0.8
            at(0.35) { b in b.S.ly.t = 0; b.kick(\.y, 45); b.S.ly.t = 0.8 }
            at(0.7) { b in b.S.ly.t = 0; b.spark(.point, at: CGPoint(x: -20, y: -9)); b.S.lx.t = -2.4; b.S.rot.t = -5 }
            at(2.1) { b in b.spark(.dock); b.S.lx.t = 0; b.S.rot.t = 0; b.face(.open, .smile) }
        case .think:
            // Агент думает: смотрит вверх, искорка кружит над головой пунктиром.
            tone(.think); face(.open, .flat); S.lx.t = 1.2; S.ly.t = -1.6; S.vr.t = 8
            if lively { spark(.halo); sparkSpd = 4 } else { spark(.rest) }
        case .wait:
            // Нужен ответ: искорка становится «?», Блик трижды стучит по ней козырьком, потом мягко пульсирует.
            tone(.urgent); face(.wide, .o); S.br.t = 1.12; S.vy.t = -1.6; S.vb.t = 2.4; S.vw.t = 16
            spark(.point, at: CGPoint(x: 13, y: -11)); S.q.t = 1
            knocks = 0
            at(0.15) { $0.knock() }
        case .agentDone:
            // Козырёк складывается в галочку, довольное приседание.
            tone(.done); face(.happy, .grin); S.ck.t = 1; kick(\.sy, -5); kick(\.sx, 5)
            at(0.2) { b in b.S.sy.t = 0.9; b.S.sx.t = 1.08; b.S.rays.t = 1 }
            at(0.6) { b in b.S.sy.t = 1; b.S.sx.t = 1; b.kick(\.sy, -4) }
            at(2.0) { b in b.S.ck.t = 0; b.face(.open, .smile); b.S.rays.t = 0 }
        case .download:
            // Козырёк — полоса прогресса, взгляд вверх, на неё.
            face(.open, .flat); S.ly.t = -1.6; S.pm.t = 1; S.pr.snap(0.04); bobA = 0
        case .downloadDone:
            // Зеленеет, сальто на 360°, козырёк складывается в галочку.
            tone(.done); kick(\.sy, -5); kick(\.sx, 5); face(.wide, .o); S.pm.t = 1; S.pr.t = 1
            at(0.16) { b in
                if b.lively { b.S.rot.t = -360 }
                b.kick(\.sy, 7); b.S.ck.t = 1; b.S.pm.t = 0
                b.burst(14, BlikRGB(0x9CFFB8), speed: 80, r: 1.5, g: 30); b.pulse = 1
                b.face(.happy, .grin); b.S.rays.t = 1; b.S.ly.t = 0
            }
            at(2.0) { b in
                if abs(b.S.rot.t) > 1 { b.S.rot.v -= b.S.rot.t; b.S.rot.t = 0 }
                b.S.ck.t = 0; b.face(.open, .smile); b.S.rays.t = 0
            }
        case .drag:
            // Файл тянут к острову: тянется навстречу, козырёк приподнят.
            face(.wide, .o); kick(\.sy, 4); S.vy.t = -2.4; S.vb.t = 1.6
            S.ly.t = 1.4; S.lx.t = 0.8; S.rot.t = 5; S.sy.t = 1.08; S.sx.t = 0.94
            if place == .shelf { S.lx.t = -1.8; S.ly.t = 1; S.rot.t = -5 }
            at(0.5) { b in b.face(.happy, .grin) }
        case .shelf where place == .shelf:
            // В полке: искорка подлетает к брошенному файлу, приносит его, и он растворяется в свете Блика.
            face(.wide, .o); S.lx.t = -2.2; S.ly.t = 1
            fileAt = T
            at(0.1) { $0.spark(.hold) }
            at(0.5) { b in b.kick(\.sy, 3); b.S.vy.t = -2; b.S.rot.t = -6 }
            at(1.15) { b in
                b.burst(8, BlikRGB(0xFFE6A3), speed: 45, r: 1.2, at: CGPoint(x: 0, y: b.homeY))
                b.spark(.dock); b.face(.happy, .grin); b.kick(\.sy, -5); b.kick(\.sx, 5)
                b.S.br.t = 1.25; b.S.rays.t = 1; b.S.lx.t = 0; b.S.ly.t = 0; b.S.vy.t = 0; b.S.rot.t = 0
            }
            at(1.9) { b in b.S.br.t = 1; b.face(.open, .smile); b.S.rays.t = 0 }
        case .shelf:
            // Искорка подхватывает файл и укладывает на полку у камеры.
            face(.wide, .o); S.ly.t = 1.4; S.lx.t = 1.2
            fileAt = T
            at(0.55) { b in b.kick(\.sy, 4); b.S.vy.t = -2.4 }
            at(1.0) { b in
                b.spark(.hold); b.S.rot.t = -8; b.S.vr.t = -10; b.S.x.t = -4; b.face(.happy, .grin)
                b.S.sy.t = 0.93; b.S.sx.t = 1.08; b.S.lx.t = -1.6; b.S.ly.t = -0.6
            }
            at(1.85) { b in
                b.burst(8, BlikRGB(0xFFE6A3), speed: 45, r: 1.2, at: CGPoint(x: -24, y: b.homeY - 4))
                b.spark(.dock); b.S.rot.t = 0; b.S.vr.t = 0; b.S.vy.t = 0; b.home(); b.S.sy.t = 1; b.S.sx.t = 1
                b.kick(\.sy, -5); b.kick(\.sx, 5); b.S.lx.t = 0; b.S.ly.t = 0; b.face(.happy, .smile)
            }
        case .charge:
            // По телу дважды пробегает волна, козырёк наполняется, как батарейка.
            tone(.charge); face(.wide, .o); S.pm.t = 1; S.pr.snap(0.3); S.pr.t = 0.3
            at(0.08) { $0.band = 0 }
            at(0.4) { $0.S.pr.t = 0.82 }
            at(0.7) { $0.band = 0 }
            at(1.32) { b in
                b.S.br.t = 1.25; b.face(.happy, .grin); b.S.rays.t = 1
                for i in 0..<4 { b.at(Double(i) * 0.11) { b in b.kick(\.sx, i % 2 == 1 ? 5 : -5); b.kick(\.sy, i % 2 == 1 ? -5 : 5) } }
                for _ in 0..<5 {
                    b.emit(b.S.x.v + .random(in: -5...5), b.S.y.v - 9, .random(in: -15...15), -6 - .random(in: 0...8), r: 1.1,
                           BlikRGB(0xE6FFB0), life: 0.7, g: 30)
                }
            }
            at(2.5) { b in b.S.br.t = 1; b.face(.open, .smile); b.S.rays.t = 0 }
            at(2.8) { $0.S.pm.t = 0 }
        case .low20, .low:
            // Мало заряда: тускнеет, козырёк провис и почти пуст, веки тяжёлые.
            let deep = m == .low
            tone(.low); S.br.t = deep ? 0.55 : 0.7; S.glow.t = 0.5; lidMax = deep ? 0.5 : 0.65; S.lid.t = lidMax
            face(.open, .flat); S.vy.t = 1.3; S.vb.t = deep ? -2.4 : -1.6; S.vw.t = 15; S.pm.t = 1; S.pr.t = deep ? 0.1 : 0.2
            bobA = 0.5; bobF = 0.2; sparkMul = 0.75
        case .full:
            // Полностью заряжен: вспышка, козырёк полный, глаза-дуги.
            tone(.charge); S.br.t = 1.35; S.pm.t = 1; S.pr.snap(0.85); S.pr.t = 1; face(.happy, .grin); kick(\.sy, -4)
            pulse = 1
            at(0.5) { $0.S.br.t = 1 }
            at(1.6) { b in b.S.pm.t = 0; b.face(.open, .smile) }
        case .awake:
            // Не давать спать: глаза распахнуты, козырёк поднят и ровный, ореол не гаснет.
            tone(.hover); face(.wide, .smile); S.vy.t = -2.2; S.vb.t = 0; S.glow.t = 1.3; blinkOK = false
            kick(\.sy, -4)
            at(2.2) { b in b.face(.open, .smile); b.blinkOK = true }
        case .notif:
            // Поворачивается к уведомлению, искорка обводит его и возвращается.
            tone(.note); kick(\.sy, 5); kick(\.sx, -4); face(.dot, .o); S.rot.t = -8; S.vr.t = -12; S.lx.t = -2.4; S.ly.t = -1
            at(0.3) { b in b.spark(.circ, at: CGPoint(x: -18, y: b.place == .under ? -14 : -4)) }
            at(2.0) { b in b.spark(.dock); b.S.rot.t = 0; b.S.vr.t = 0; b.S.lx.t = 0; b.S.ly.t = 0; b.face(.open, .smile); b.kick(\.sy, -3) }
        case .nod:
            // Мелкое «готово»: двойной кивок.
            face(.happy, .smile)
            kick(\.y, 40); S.ly.t = 0.8
            at(0.3) { b in b.S.ly.t = 0; b.kick(\.y, 30) }
            at(0.9) { b in b.face(.open, .smile) }
        case .volume:
            // Громкость и яркость: козырёк на мгновение — полоса уровня.
            S.pm.t = 1; S.vb.t = 0; S.vw.t = 20
        case .pods:
            // Наушники: козырёк выгибается дужкой, по бокам появляются чашечки — Блик их надел и покачивается.
            face(.wide, .o); S.vy.t = -3; S.vb.t = 2
            at(0.15) { b in b.S.vb.t = 3.2; b.S.vw.t = 30; b.S.vy.t = 2; b.S.ph.t = 1 }
            at(0.45) { b in b.S.sy.t = 0.9; b.S.sx.t = 1.08; b.kick(\.sy, -3); b.face(.happy, .smile) }
            at(0.7) { b in b.S.sy.t = 1; b.S.sx.t = 1 }
            at(2.35) { b in b.S.ph.t = 0; b.S.rot.t = 0; b.S.vb.t = 0.8; b.S.vw.t = 18; b.S.vy.t = 0; b.face(.open, .smile) }
        case .night:
            // Гаснет до ночника, ложится плашмя, козырёк укрывает его одеялом.
            tone(.night); S.br.t = 0.45; S.glow.t = 0.5; face(.closed, .blank)
            S.sx.t = 1.16; S.sy.t = 0.74; S.y.t = homeY + 1.5; S.vy.t = 1.4; S.vb.t = 1.2; S.vw.t = 21
            bobA = 0.6; bobF = 0.16; spark(.rest); blinkOK = false
        case .away:
            // Долго без дела: засыпает, как ночью, но в своём цвете.
            S.br.t = 0.62; S.glow.t = 0.6; face(.closed, .blank)
            S.sx.t = 1.12; S.sy.t = 0.8; S.y.t = homeY + 1.2; S.vy.t = 1.2; S.vb.t = 1.2; S.vw.t = 20
            bobA = 0.6; bobF = 0.16; spark(.rest); blinkOK = false
        case .wake:
            // Приоткрывает глаза, потягивается, встряхивается и разгорается тёплым светом.
            tone(.night); col = BlikTone.night.rgb
            S.br.snap(0.45); S.glow.snap(0.5); S.sx.snap(1.16); S.sy.snap(0.74)
            S.br.t = 0.45; S.glow.t = 0.5; S.sx.t = 1.16; S.sy.t = 0.74; S.y.t = homeY + 1.5
            S.vy.t = 1.4; S.vb.t = 1.2; S.vw.t = 21; spark(.rest); blinkOK = false
            eye = .closed; mouth = .blank
            at(0.6) { b in b.lidMax = 0.45; b.face(.open, .blank) }
            at(1.3) { $0.blink() }
            at(1.75) { b in
                b.lidMax = 1; b.S.sx.t = 0.9; b.S.sy.t = 1.1; b.S.y.t = b.homeY; b.S.vy.t = -1.5; b.S.vb.t = 2; b.S.vw.t = 16
                b.face(.closed, .yawn)
            }
            at(2.65) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.S.vy.t = 0; b.S.vb.t = 0.8; b.S.vw.t = 18; b.kick(\.sx, 8); b.kick(\.sy, -8)
                for i in 0..<4 { b.at(Double(i) * 0.08) { b in b.kick(\.rot, (i % 2 == 1 ? 1 : -1) * 140); b.kick(\.vr, (i % 2 == 1 ? -1 : 1) * 200) } }
                b.face(.open, .smile); b.spark(.dock)
            }
            at(3.05) { b in
                b.tone(.amber); b.S.br.t = 1.4; b.S.glow.t = 1.4; b.pulse = 1
                b.burst(8, BlikRGB(0xFFE6A3), speed: 55, r: 1.3); b.face(.happy, .grin); b.S.rays.t = 1
            }
            at(3.95) { b in b.S.br.t = 1; b.S.glow.t = 1; b.face(.open, .smile); b.S.rays.t = 0; b.blinkOK = true }
        case .micOff:
            // Микрофон выключен: рот на молнии, веки наполовину, свет приглушён и ровный.
            lidMax = 0.62; S.br.t = 0.9; S.glow.t = 0.85; bobA = 0.6; bobF = 0.25
            face(.open, .flat)
        case .error:
            // Вздрагивает, краснеет, козырёк ломается пополам; через пару секунд вздыхает и чинит его.
            tone(.error); face(.x, .o); kick(\.sy, 6); kick(\.sx, -6); S.spl.t = 1; S.br.t = 1.15
            for i in 0..<4 { at(0.12 + Double(i) * 0.12) { b in b.kick(\.x, (i % 2 == 1 ? 1 : -1) * 200); b.kick(\.rot, (i % 2 == 1 ? 1 : -1) * 150) } }
            at(0.72) { b in
                b.face(.worried, .sad); b.S.br.t = 0.9
                b.emit(b.S.x.v + 12, b.S.y.v - 6, 8, -6, r: 1.5, BlikRGB(0xBFE3FF), life: 1, g: 30)
            }
            at(2.3) { b in b.S.sy.t = 0.9; b.S.sx.t = 1.06 }
            at(2.85) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.kick(\.sy, -4); b.kick(\.voy, -30); b.S.spl.t = 0
                b.tone(.amber); b.S.br.t = 1; b.face(.open, .smile)
            }
        }
    }

    /// Стук по «?»: максимум три раза, потом только мягкий пульс.
    private func knock() {
        knocks += 1
        kick(\.sx, -4); kick(\.sy, 4)
        at(0.13) { b in
            b.S.x.t = 3; b.S.rot.t = 8; b.kick(\.sx, 6); b.kick(\.sy, -5); b.S.lx.t = 2.4; b.S.ly.t = -1
        }
        at(0.62) { b in b.kick(\.gs, 6); b.pulse = 1 }
        at(0.88) { b in b.kick(\.gs, 6); b.pulse = 1 }
        at(1.2) { b in b.home(); b.S.rot.t = 0; b.S.lx.t = 1.2; b.S.ly.t = -0.6 }
        if knocks < 3 || manual == .wait {
            at(1.95) { $0.knock() }
        } else {
            at(1.8) { b in
                b.calmWait = true; b.sparkWobble = false; b.face(.open, .smile)
                b.S.br.t = 1; b.S.vy.t = 0; b.S.vb.t = 1.4
            }
        }
    }

    // MARK: Кадр

    func step(to date: Date) {
        // Часы идут по настоящему времени (до 1 с за кадр — после паузы не прыгаем далеко);
        // пружины шагают мелкими подшагами ниже.
        let dt: Double = last.map { min(1, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        T += dt
        tt += dt
        runQueue()
        zip.step(T)
        if let end = reactionEnd, T >= end {
            reactionEnd = nil
            if let m = manual { if Self.duration(m) != nil { enter(m) } } else { enter(base) }
        }
        let ks = Self.unit * S.sc.v
        // Козырёк отстаёт от тела: инерция без отдельной анимации.
        S.voy.t = BlikGeometry.clamp(-(S.y.vel / ks) * 0.016 + 15 * 0.012 * S.sy.vel, -3.5, 3.5)
        S.vox.t = BlikGeometry.clamp(-(S.x.vel / ks) * 0.012, -4, 4)
        tick(dt)
        blink(dt)
        sceneTick()
        aimSpark(CGFloat(dt), ks: ks)
        if lookSpark {
            let dx = S.gx.v, dy = S.gy.v, d = max(1, sqrt(dx * dx + dy * dy)), fall = min(1, d / 18)
            S.lx.t = dx / d * 2.6 * fall; S.ly.t = dy / d * 1.7 * fall
        }
        if calm { S.sx.t = S.sx.t == 1 ? 1 : S.sx.t; S.rot.t = abs(S.rot.t) > 30 ? 0 : S.rot.t }
        let n = max(1, Int((dt * 240).rounded(.up)))
        let h = CGFloat(dt) / CGFloat(n)
        for _ in 0..<n { for k in Rig.all { S[keyPath: k].step(h, calm: calm) } }
        col = col.mix(colT, min(1, CGFloat(dt) * 5))
        pulse *= CGFloat(exp(-dt * 6))
        if band >= 0 { band += CGFloat(dt / 0.6); if band > 1 { band = -1 } }
        stepParticles(CGFloat(min(dt, 0.1)))  // частицы — не больше 0,1 с за кадр
        // Росчерк смотрит строго назад; направление сглажено.
        let vx = S.x.vel, vy = S.y.vel, spd = sqrt(vx * vx + vy * vy)
        if spd > 1 {
            let k = min(1, CGFloat(dt) * 14)
            tdx += (-vx / spd - tdx) * k; tdy += (-vy / spd - tdy) * k
        }
        if spd / ks > 110, lively, Double.random(in: 0...1) < 0.8 {
            emit(S.x.v - vx / spd * 16, S.y.v - vy / spd * 10, -vx * 0.05, -vy * 0.05, r: 0.9 + .random(in: 0...1), col.mix(.white, 0.4), life: 0.4)
        }
        ambient()
        // Искорка у козырька следует за его едва заметным «дыханием» и не замирает никогда:
        // в покое это плавное движение (30 кадров), а не быстрое (60).
        let sparkKeys: Set<WritableKeyPath<Rig, Spring>> = [\.gx, \.gy, \.gs]
        let sparkIdle = sparkMode == .dock || sparkMode == .rest || sparkMode == .halo
        let settled = Rig.all.allSatisfy { (sparkIdle && sparkKeys.contains($0)) || S[keyPath: $0].settled }
        // Дрожь в сотые доли пикселя глазом не видна — её не считаем движением.
        let sparkDrift = sparkIdle && sparkKeys.contains { k in
            let sp = S[keyPath: k]; return abs(sp.v - sp.t) > 0.05 || abs(sp.vel) > 0.5 }
        let colorDone = abs(col.r - colT.r) + abs(col.g - colT.g) + abs(col.b - colT.b) < 0.004
        // Шлейф ореола («думаю») сыплет искры без перерыва, пока агент работает, — ему хватает плавного режима.
        // Ноты под музыку — мелкие и медленные, им тоже хватает 30 кадров.
        let sparksFast = !particles.isEmpty && sparkMode != .halo && mood != .music
        let quick = reactionEnd != nil || !queue.isEmpty || !settled || sparksFast || fileAt != nil || !colorDone
            || mood == .music || band >= 0 || pulse > 0.02 || zip.moving
            || sparkMode == .orbit || sparkMode == .wave || sparkMode == .circ || (sparkMode == .point && sparkWobble)
        fast = quick
        // Покачивание — только для настоящих движений, не для моргания (веки и одиночные «удары» по общим часам).
        let sparkMoving = sparkMode == .orbit || sparkMode == .wave || sparkMode == .circ || (sparkMode == .point && sparkWobble)
        let acting = reactionEnd != nil || queue.contains { $0.tok != nil } || sparksFast || fileAt != nil || !colorDone
        let looping = mood == .music || band >= 0 || pulse > 0.02 || zip.moving || sparkMoving
        let lidKey: WritableKeyPath<Rig, Spring> = \.lid
        let restSettled = Rig.all.allSatisfy { k in k == lidKey || (sparkIdle && sparkKeys.contains(k)) || S[keyPath: k].settled }
        let lidOnly = !acting && !looping && restSettled
        let wantBob: CGFloat = (quick && !lidOnly) || mood == .night || mood == .away ? bobA : 0
        bobLive += (wantBob - bobLive) * min(1, CGFloat(dt) * 3)
        // Хвост затухает плавно; обнуляем только совсем незаметный остаток.
        if wantBob == 0, bobLive < 0.01 { bobLive = 0 }
        // Без движения (Reduce Motion) покачивание и дыхание не рисуются — их не считаем.
        let bobVisible = bobLive > 0.02 && !calm
        let gentle = sparkDrift || !zees.isEmpty || bobVisible || mood == .wait || mood == .think || sparkMode == .halo
        // Эквалайзер под музыку, «думаю» и «жду» — ровные движения, глаз не различит на 30 и 60 кадрах — 60 только для настоящих движений.
        let lively60 = reactionEnd != nil || !queue.isEmpty || fileAt != nil || zip.moving || sparksFast
            || sparkMode == .orbit || sparkMode == .wave || sparkMode == .circ || (sparkMode == .point && sparkWobble)
        let rhythmOnly = quick && !lively60 && (mood == .music || band >= 0 || pulse > 0.02 || mood == .think || mood == .wait
            || mood == .download || mood == .timer)
        // Сон: медленное покачивание и дрейф «z» — 12 кадров хватает.
        let sleepy = !quick && !sparkDrift && sparkMode != .halo && (mood == .night || mood == .away)
        var want: Double = quick && !rhythmOnly ? 1.0 / 60 : quick || gentle ? (sleepy ? 1.0 / 12 : 1.0 / 30) : 0.25
        // Агент думает или ждёт, а у Mac никого нет — петли хватает и на 15 кадрах.
        if away, mood == .think || mood == .wait, !lively60, want < 1.0 / 15 { want = 1.0 / 15 }
        let wantI = want
        if interval != wantI { DispatchQueue.main.async { [weak self] in if self?.interval != wantI { self?.interval = wantI } } }
        let gone = place == .hidden && S.mo.t < 0.01 && S.mo.v < 0.01
        if vanished != gone { DispatchQueue.main.async { [weak self] in if self?.vanished != gone { self?.vanished = gone } } }
    }

    /// Отладка: почему кадров много.
    var debugState: String {
        let settled = Rig.all.allSatisfy { S[keyPath: $0].settled }
        var r: [String] = []
        if reactionEnd != nil { r.append("reaction") }
        if !queue.isEmpty { r.append("queue") }
        if !settled {
            let keys = Rig.all.filter { !S[keyPath: $0].settled }.map { k in
                let sp = S[keyPath: k]; return "\(k) v=\(sp.v) t=\(sp.t) vel=\(sp.vel)" }
            r.append("unsettled [\(keys.joined(separator: "; "))]")
        }
        if !particles.isEmpty { r.append("particles \(particles.count)") }
        if fileAt != nil { r.append("file") }
        if mood == .music { r.append("music") }
        if band >= 0 { r.append("band") }
        if pulse > 0.02 { r.append("pulse") }
        if zip.moving { r.append("zip") }
        r.append("spark \(sparkMode)")
        return "interval \(interval) mood \(mood) " + r.joined(separator: ", ")
    }

    private func stepParticles(_ dt: CGFloat) {
        for i in particles.indices {
            particles[i].life -= dt
            particles[i].vx *= 1 - 1.6 * dt
            particles[i].vy = particles[i].vy * (1 - 1.6 * dt) + particles[i].g * dt
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
        }
        particles.removeAll { $0.life <= 0 }
        for i in zees.indices {
            zees[i].life -= dt
            zees[i].x += zees[i].vx * dt
            zees[i].y -= 3 * dt
        }
        zees.removeAll { $0.life <= 0 }
    }

    /// Куда лететь искорке в этом кадре (в единицах персонажа от центра тела).
    private func aimSpark(_ dt: CGFloat, ks: CGFloat) {
        let rr = S.rot.v * .pi / 180
        let wob: CGFloat = calm || !sparkWobble ? 0 : 1
        let t = CGFloat(T)
        let x = S.x.v, y = S.y.v
        var target = CGPoint.zero, gsT: CGFloat = 0.7, front = true
        switch sparkMode {
        case .dock:
            let v = BlikGeometry.visor(visor())
            target = BlikGeometry.rot(CGPoint(x: v.end.x + 2.4, y: v.end.y - 2.2), around: .zero, rr)
        case .rest:
            let V = visor()
            target = BlikGeometry.rot(CGPoint(x: V.x + 3.5, y: V.y - 2.6), around: .zero, rr); gsT = 0.55
        case .orbit:
            sparkA += (calm ? min(1, sparkSpd) : sparkSpd) * dt
            target = CGPoint(x: cos(sparkA) * 21, y: sin(sparkA) * 8 - 3); front = sin(sparkA) > -0.15; gsT = 0.85
        case .halo:
            sparkA += (calm ? min(1, sparkSpd) : sparkSpd) * dt
            target = CGPoint(x: cos(sparkA) * 9, y: -16 + sin(sparkA) * 2.2); front = sin(sparkA) > 0; gsT = 0.75
            every("trail", 0.07) { _ in
                emit(x + S.gx.v * ks, y + S.gy.v * ks, 0, 0, r: 0.85, col.mix(.white, 0.5), life: 0.5)
            }
        case .wave:
            target = CGPoint(x: 19 + sin(t * 8) * 3 * wob, y: -15 + cos(t * 16) * 1.2 * wob); gsT = 1
        case .point:
            target = CGPoint(x: (sparkPoint.x - x) / ks, y: (homeY + sparkPoint.y - y) / ks + sin(t * 5) * 1.1 * wob); gsT = 1
        case .hold:
            let f = file() ?? (CGPoint(x: 10, y: homeY - 6), 1, 1)
            target = CGPoint(x: (f.0.x - x) / ks, y: (f.0.y - 7 - y) / ks); gsT = 1
        case .circ:
            target = CGPoint(x: (sparkPoint.x + cos(t * 7) * 14 * wob - x) / ks, y: (homeY + sparkPoint.y + sin(t * 7) * 8 * wob - y) / ks); gsT = 1
        }
        sparkFront = front
        S.gx.t = target.x; S.gy.t = target.y; S.gs.t = gsT * sparkMul
    }

    /// Файл, который искорка несёт на полку: где он, масштаб, прозрачность.
    func file() -> (CGPoint, CGFloat, CGFloat)? {
        guard let a = fileAt.map({ T - $0 }) else { return nil }
        let base = homeY
        func ease(_ u: Double) -> CGFloat { CGFloat(1 - pow(1 - min(1, max(0, u)), 3)) }
        if place == .shelf {
            // Лежит там, куда бросили; искорка несёт его к Блику, он тает в свете.
            let start = CGPoint(x: -60, y: base + 14)
            if a < 0.5 { return (start, 1, min(1, CGFloat(a) / 0.12)) }
            if a < 1.1 {
                let e = ease((a - 0.5) / 0.6)
                return (CGPoint(x: start.x + (-12 - start.x) * e, y: start.y + (base - 10 - start.y) * e - sin(e * .pi) * 8), 1, 1)
            }
            if a < 1.4 {
                let e = ease((a - 1.1) / 0.3)
                return (CGPoint(x: -12 + 12 * e, y: base - 10 + 10 * e), 1 - 0.8 * e, 1 - e)
            }
            if a > 1.6 { DispatchQueue.main.async { [weak self] in self?.fileAt = nil } }
            return nil
        }
        if a < 1.0 {
            let e = ease(a / 1.0)
            let p = CGPoint(x: 40 + (14 - 40) * e, y: base + 40 + (-2 - 40) * e - sin(e * .pi) * 10)
            return (p, 1, min(1, CGFloat(a) / 0.15))
        } else if a < 1.55 {
            let e = ease((a - 1.0) / 0.55)
            return (CGPoint(x: 14 - 10 * e, y: base - 2 - 10 * e), 1, 1)
        } else if a < 1.85 {
            let e = ease((a - 1.55) / 0.3)
            return (CGPoint(x: 4 - 28 * e, y: base - 12 + 8 * e), 1 - 0.7 * e, 1 - e)
        }
        if a > 2.2 { DispatchQueue.main.async { [weak self] in self?.fileAt = nil } }
        return nil
    }

    private func visor() -> BlikVisor {
        let breath = breathNow
        let syv = S.sy.v * breath, sxv = S.sx.v / sqrt(breath)
        let topY = 7.5 - 15 * syv
        var V = BlikVisor()
        V.x = S.vox.v + S.lx.v * 0.35
        V.y = topY + (BlikPose.visorY + 7.5) + S.vy.v + S.voy.v
        V.w = S.vw.v * sqrt(max(0.1, sxv))
        V.b = S.vb.v
        V.r = S.vr.v
        V.eq = BlikGeometry.clamp(S.eq.v, 0, 1)
        V.lv = lv
        V.split = BlikGeometry.clamp(S.spl.v, 0, 1)
        V.check = BlikGeometry.clamp(S.ck.v, 0, 1)
        V.pm = BlikGeometry.clamp(S.pm.v, 0, 1)
        V.pr = S.pr.v
        return V
    }

    private var breathNow: CGFloat { 1 + CGFloat(sin(T * 2 * .pi * 0.23)) * 0.02 * (calm ? 0 : 1) * min(1, bobLive) }

    private func tick(_ dt: Double) {
        switch mood {
        case .music, .next:
            let (L, level) = levels()
            lv = L
            S.glow.t = 0.9 + level * 0.5
            guard mood == .music else { break }
            every("b", 0.536) { n in
                pulse = 1
                kick(\.sy, -3.2); kick(\.sx, 2.6)
                S.rot.t = calm ? 0 : (n % 2 == 1 ? 6 : -6) * min(1, amp)
                if n % 4 == 0 {
                    emit(S.x.v + .random(in: -5...5), S.y.v - 12, .random(in: -7...7), -10, r: 1.1, col.mix(.white, 0.45), life: 0.7, g: 4)
                }
                if n % 8 == 0, n > 0, !calm {
                    face(.star, .grin)
                    at(0.52) { $0.face(.happy, .smile) }
                }
            }
        case .timer:
            if manual == .timer {
                S.pr.t = CGFloat(0.95 - (tt / 30).truncatingRemainder(dividingBy: 0.9))
            } else if let p = timerProgress?() {
                S.pr.t = CGFloat(max(0.04, 1 - p))
            }
            every("tk", 1) { n in if n > 0 { kick(\.gs, -5) } }
        case .think:
            every("s", 2.3) { n in
                guard n > 0 else { return }
                S.vr.t = -S.vr.t
                S.rot.t = S.vr.t > 0 ? 2.5 : -2.5
                blink()
            }
        case .pods:
            if tt > 0.8, tt < 2.3, !calm { S.rot.t = CGFloat(sin((tt - 0.8) * 3.4)) * 5 }
        case .wait:
            if calmWait { S.glow.t = 1 + 0.25 * CGFloat(sin(tt * 2.4)) }
        case .download:
            if manual == .download {
                S.pr.t = CGFloat(0.05 + (tt / 4).truncatingRemainder(dividingBy: 0.95))
            } else {
                // Шаг в 1 %: мелкие сдвиги прогресса не будят пружину каждый кадр.
                S.pr.t = CGFloat(max(0.04, ((downloadProgress?() ?? 0.3) * 100).rounded() / 100))
            }
        case .volume:
            let v = manual == .volume ? 0.5 + 0.45 * sin(tt * 4) : (lastSnap.volume ?? 0.5)
            S.pr.t = CGFloat(max(0.04, v))
            if v <= 0.001, eye != .closed { face(.closed, .flat) }
        case .low, .low20:
            every("sh", 3.3) { n in
                guard n > 0 else { return }
                kick(\.sx, 3)
                at(0.09) { $0.kick(\.sx, -3) }
                at(0.18) { $0.kick(\.sx, 2) }
            }
        case .night, .away:
            if tt > 0.6 { every("z", 1.7) { _ in zee() } }
        default:
            break
        }
    }

    /// Четыре полоски: живой звук, если есть перехват, иначе ритм-имитация.
    private func levels() -> ([CGFloat], CGFloat) {
        if let b = bars?(), b.count >= 4 {
            let l = Array(b.prefix(4))
            return (l, l.reduce(0, +) / 4)
        }
        let t = CGFloat(tt), a: CGFloat = calm ? 0.5 : 1
        let l = (0..<4).map { i -> CGFloat in
            let f = CGFloat(i)
            return BlikGeometry.clamp(0.5 + (0.3 * sin(t * (8 + f * 2.7) + f * 1.7) + 0.22 * sin(t * (15 - f * 1.3))) * a + pulse * 0.25 * a, 0.06, 1)
        }
        let level = 0.5 + 0.22 * sin(t * 7.1) + 0.18 * sin(t * 13.3 + 1) + 0.1 * sin(t * 23 + 2)
        return (l, level)
    }

    private func blink(_ dt: Double) {
        blinkT -= dt
        guard blinkT <= 0 else { return }
        blinkT = Double.random(in: 2.3...6.1)
        guard blinkOK, S.lid.t > 0, [.open, .dot, .wide, .focus, .worried, .sly].contains(eye) else { return }
        blink()
    }

    // MARK: Сценки в покое

    /// Изредка сам: оглядывается, гоняется за искоркой, заглядывает за край камеры, зевает.
    private func sceneTick() {
        guard mood == .idle, place == .wing, lively, reactionEnd == nil, manual == nil || manual == .idle, T >= nextScene else { return }
        let scenes: [(Int, Double)] = [(0, 4), (1, 2), (2, 2), (3, 2)]
        let pool = scenes.filter { $0.0 != lastScene }
        var r = Double.random(in: 0..<pool.reduce(0) { $0 + $1.1 })
        var pick = pool[0].0
        for s in pool { r -= s.1; if r <= 0 { pick = s.0; break } }
        lastScene = pick
        let len: Double
        switch pick {
        case 0:
            // Оглядывается: козырёк качается вслед за взглядом.
            S.lx.t = 2.4; S.ly.t = 0.3; S.vr.t = 6
            at(0.8) { b in b.S.lx.t = -2.4; b.S.ly.t = -0.5; b.S.vr.t = -6 }
            at(1.6) { b in b.S.lx.t = 0; b.S.ly.t = 0; b.S.vr.t = 0; b.blink() }
            len = 2.2
        case 1:
            // Догоняет взглядом свою искорку.
            spark(.orbit); sparkSpd = 5; lookSpark = true
            at(1.6) { b in
                b.spark(.dock); b.sparkSpd = 1.1; b.lookSpark = false; b.S.lx.t = 0; b.S.ly.t = 0
                b.kick(\.sy, -3); b.kick(\.sx, 3); b.face(nil, .grin)
                b.at(0.8) { $0.face(nil, .smile) }
            }
            len = 2.6
        case 2:
            // Заглядывает за край камеры.
            kick(\.sx, -2)
            at(0.12) { b in b.S.x.t = -7; b.S.rot.t = -8; b.S.vr.t = -12; b.S.lx.t = -2.6; b.S.ly.t = -0.4; b.face(.dot, .o) }
            at(1.5) { b in b.S.lx.t = 1 }
            at(1.85) { b in b.home(); b.S.rot.t = 0; b.S.vr.t = 0; b.S.lx.t = 0; b.face(.open, .smile); b.kick(\.rot, 80) }
            len = 2.6
        default:
            // Зевок: козырёк взлетает аркой, потом встряхивается.
            S.sy.t = 1.12; S.sx.t = 0.92; S.vy.t = -3; S.vb.t = 2; face(.closed, .yawn)
            at(0.95) { b in
                b.S.sy.t = 1; b.S.sx.t = 1; b.S.vy.t = 0; b.S.vb.t = 0.8; b.kick(\.sx, 4); b.kick(\.sy, -4); b.face(.open, .smile)
            }
            len = 1.9
        }
        let gap = manual == .idle ? Double.random(in: 3...6) : Double.random(in: 20...90)
        nextScene = T + len + gap
    }

    /// Долго без дела — засыпает; поздно ночью — гаснет до ночника.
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

    struct Frame {
        var pose: BlikPose
        var offset: CGPoint
        var scale: CGFloat
        var opacity: CGFloat
    }

    func frame() -> Frame {
        let ks = Self.unit * S.sc.v
        let still: CGFloat = calm ? 0 : 1
        let bob = CGFloat(sin(T * 2 * .pi * Double(bobF))) * bobLive * still
        let breath = breathNow
        var p = BlikPose()
        p.color = col
        p.br = S.br.v
        p.glow = S.glow.v * (1 + pulse * 0.35)
        p.sx = S.sx.v / sqrt(breath)
        p.sy = S.sy.v * breath
        p.rot = S.rot.v
        let vx = S.x.vel, vy = S.y.vel, spd = sqrt(vx * vx + vy * vy)
        if !calm {
            p.stretch = min(0.42, spd / 950)
            p.stretchAngle = atan2(vy, vx)
            let su = spd / ks
            if su > 45 {
                let l = max(0.0001, sqrt(tdx * tdx + tdy * tdy))
                p.streak = CGVector(dx: tdx / l, dy: tdy / l)
                p.streakLength = min(30, (su - 45) * 0.07)
            }
        }
        p.lookX = S.lx.v; p.lookY = S.ly.v
        p.eye = eye
        p.lid = S.lid.v
        p.mouth = mouth
        p.zip = zip.value
        p.visor = visor()
        p.spark = CGPoint(x: S.gx.v, y: S.gy.v)
        let spin = calm ? 15 : CGFloat((T * 40).truncatingRemainder(dividingBy: 360))
        p.sparkSpin = spin
        p.sparkScale = S.gs.v * (calm ? 1 : 0.88 + 0.12 * CGFloat(sin(T * 9)))
        p.sparkFront = sparkFront
        p.question = BlikGeometry.clamp(S.q.v, 0, 1)
        p.phones = BlikGeometry.clamp(S.ph.v, 0, 1.2)
        p.rays = S.rays.v
        p.band = band
        p.px = 40 * ks
        p.mirrored = mirrored
        return Frame(pose: p, offset: CGPoint(x: S.x.v, y: S.y.v + bob), scale: ks, opacity: BlikGeometry.clamp(S.mo.v, 0, 1))
    }
}

// MARK: - Холст

/// Холст Блика: частицы, «z», файл и сам персонаж. Слева всё зеркально вокруг точки дома.
struct BlikCanvas: View {
    let brain: BlikBrain
    let size: CGSize
    let home: CGPoint
    var paused = false
    /// Остров не на активном экране — кадр стоит, пока его не оживят.
    var frozen = false

    var body: some View {
        TimelineView(.animation(minimumInterval: brain.interval, paused: frozen || (paused && (brain.interval >= 0.25 || brain.vanished)))) { tl in
            Canvas { ctx, _ in
                brain.step(to: tl.date)
                BlikScene.draw(brain, home: home, zoom: 1, in: ctx)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

enum BlikScene {
    static func draw(_ brain: BlikBrain, home: CGPoint, zoom: CGFloat, in ctx: GraphicsContext) {
        let f = brain.frame()
        guard f.opacity > 0.01 else { return }
        var w = ctx
        w.translateBy(x: home.x, y: home.y)
        w.scaleBy(x: zoom, y: zoom)
        if brain.mirrored { w.scaleBy(x: -1, y: 1) }
        w.opacity = Double(f.opacity)
        for q in brain.particles {
            let lk = q.life / q.max, r = q.r * (0.35 + 0.65 * lk)
            var c = w
            c.opacity = Double(f.opacity * lk)
            c.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(q.color.color))
        }
        for z in brain.zees {
            let zp = 1 - z.life / z.max
            var c = w
            c.opacity = Double(f.opacity) * sin(Double(zp) * .pi) * 0.9
            c.translateBy(x: z.x, y: z.y)
            if brain.mirrored { c.scaleBy(x: -1, y: 1) }
            c.draw(Text("z").font(.system(size: 11 + 2.5 * zp, weight: .bold)).foregroundColor(Color(hex: 0x9FB0FF)), at: .zero)
        }
        if let (p, s, o) = brain.file() {
            var c = w
            c.opacity = Double(f.opacity * o)
            let fl = BulkGeometry.file(x: p.x, y: p.y, s: 1.6 * s)
            c.fill(fl.sheet, with: .color(Color(hex: 0xEEF1F7)))
            c.fill(fl.fold, with: .color(Color(hex: 0xC3CAD8)))
            c.stroke(fl.lines, with: .color(Color(hex: 0x9AA3B5)), lineWidth: 0.6 * 1.6 * s)
        }
        var c = w
        c.translateBy(x: f.offset.x, y: f.offset.y)
        c.scaleBy(x: f.scale, y: f.scale)
        BlikPainter.draw(f.pose, in: c)
    }
}

// MARK: - Самопроверка

/// Раскадровка всех состояний Блика в PNG: полоска острова ×4, пять моментов на состояние.
enum BlikRender {
    static func sheet(to dir: URL, calm: Bool = false, left: Bool = false) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let k: CGFloat = 4
        let cell = CGSize(width: 75 * k, height: 62 * k)
        let moments: [Double] = [0.15, 0.6, 1.2, 2.0, 3.0]
        for m in BulkMood.allCases {
            let b = BlikBrain()
            b.calm = calm
            b.mirrored = left
            b.edge = 16
            b.preview(m)
            var date = Date(timeIntervalSinceReferenceDate: 1000)
            b.step(to: date)
            var sim = 0.0
            var images: [NSImage] = []
            for target in moments {
                while sim < target { date += 1.0 / 120; sim += 1.0 / 120; b.step(to: date) }
                let view = Canvas { ctx0, size in
                    var ctx = ctx0
                    ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x24283A)))
                    let home = CGPoint(x: size.width * (left ? 0.38 : 0.62), y: 16 * k)
                    ctx.fill(Path(roundedRect: CGRect(x: left ? home.x - 23 * k : home.x - 150 * k, y: -20, width: 173 * k, height: 32 * k + 20),
                                  cornerRadius: 12 * k), with: .color(.black))
                    BlikScene.draw(b, home: home, zoom: k, in: ctx)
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
