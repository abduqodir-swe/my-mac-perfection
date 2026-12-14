import AppKit
import Core
import SwiftUI

/// Мозг Кляксы. Каждое состояние — чистая функция времени (поза + куда встать), как в эталоне:
/// позы смешиваются 250 мс, импульсы (вздрог, прыжок, сплющивание) добавляются поверх в полную силу с t = 0,
/// дыхание и моргание идут от общих часов и не дёргаются при смене состояний.
/// Один экземпляр: якорь пружинит между «выглядывает из-за камеры» и «крыло»; когда крылья заняты событием,
/// Клякса «Кап» — стекает каплей по чернильной нити и висит под островом.
@Observable final class KlyaksaBrain: MascotBrain {
    private(set) var interval: Double = 1.0 / 60
    /// Спрятана и растворилась: холст пуст, кадры можно не считать.
    private(set) var vanished = false
    /// Прячется за камерой: остров в покое почти облегает вырез.
    private(set) var peeking = true
    /// Остров должен перестроиться (ширина крыла поменялась).
    @ObservationIgnored var onLayout: (() -> Void)?

    @ObservationIgnored var manual: BulkMood?
    @ObservationIgnored var mirrored = false
    @ObservationIgnored var calm = false
    @ObservationIgnored var amp: CGFloat = 1
    /// От дома до нижнего края острова, pt.
    @ObservationIgnored var edge: CGFloat = 16
    /// От дома до края выреза камеры, pt (дом — середина крыла).
    @ObservationIgnored var wingHalf: CGFloat = 23
    /// От дома до верхнего края экрана, pt (отрицательное).
    @ObservationIgnored var top: CGFloat = -16
    /// Дом на экране (y вверх) — чтобы глаза следили за курсором.
    @ObservationIgnored var homeOnScreen: CGPoint?
    /// Настройка «Клякса в крыле: всегда».
    @ObservationIgnored var alwaysInWing = false
    @ObservationIgnored var timerProgress: (() -> Double?)?
    @ObservationIgnored var downloadProgress: (() -> Double?)?
    @ObservationIgnored var audio: (() -> (CGFloat, CGFloat)?)?

    static let peekSide: CGFloat = 16

    /// Высота выреза, pt (в открытом острове Клякса не рисуется в вырезе).
    @ObservationIgnored var notchHeight: CGFloat = 32
    /// От дома до внутреннего края открытого острова снаружи, pt.
    @ObservationIgnored var openRight: CGFloat = 80
    /// Вкладки открытого острова слева направо: ключ и середина (pt от дома).
    @ObservationIgnored var tabsNow: (() -> [(String, CGPoint)])?
    /// Подсветить вкладку, на которую показывает щупальце (nil — снять).
    @ObservationIgnored var onTour: ((String?) -> Void)?
    /// Обход вкладок уже был после запуска.
    @ObservationIgnored var toured = false
    @ObservationIgnored private var openT0: Double = 0
    @ObservationIgnored private var tourOn = false
    @ObservationIgnored private var tourKey: String?
    /// Шаг обхода, с: щупальце показывает на одну вкладку.
    static let tourStep: Double = 1.2

    // MARK: Часы и состояние

    @ObservationIgnored private(set) var T: Double = 0
    @ObservationIgnored private var last: Date?
    private struct Run { var m: BulkMood; var t0: Double }
    @ObservationIgnored private var cur = Run(m: .idle, t0: 0)
    @ObservationIgnored private var blend: (run: Run, at: Double, settledAt: Double?)?
    @ObservationIgnored private var base: BulkMood = .idle
    @ObservationIgnored private var reactionEnd: Double?
    @ObservationIgnored private var queue: [(m: BulkMood, at: Double)] = []
    @ObservationIgnored private var cool: [BulkMood: Double] = [:]
    @ObservationIgnored private var ackT: Double = -9
    /// Фоновые состояния с повторами, которые уже отыграли свои три раза: при возврате — сразу тихая поза.
    @ObservationIgnored private var settledOnce: Set<BulkMood> = []
    @ObservationIgnored private var place: BulkPlace = .wing
    @ObservationIgnored private var lastSnap = BulkSnapshot()
    @ObservationIgnored private var away = false
    @ObservationIgnored private var ambientAt: Double = 0
    private let log = Log.logger("Klyaksa")

    enum Game: CaseIterable { case look, drip, juggle, knock
        var length: Double { switch self { case .look: 4.4; case .drip: 4; case .juggle: 5.1; case .knock: 4.3 } }
    }
    @ObservationIgnored private var game: (g: Game, t0: Double)?
    @ObservationIgnored private var gameNext: Double = 45
    @ObservationIgnored private var gameIdx = 0

    @ObservationIgnored private var blinkAt: Double = 1.4
    @ObservationIgnored private var blinks: [Double] = []

    /// Якорь фигуры (pt от дома) и его пружина.
    struct Anchor { var x: CGFloat; var y: CGFloat; var s: CGFloat }
    enum Key { case peek, wing }
    @ObservationIgnored private var A = Anchor(x: -24.5, y: 13, s: 0.4)
    @ObservationIgnored private var AV = Anchor(x: 0, y: 0, s: 0)
    @ObservationIgnored private var atPeek = true
    /// Переходы между местами: «Кап» вниз по нити, прыжок обратно, прятки при раскрытии острова, появление.
    enum Move { case kap, drip, hop, hide, pop }
    @ObservationIgnored private var move: (kind: Move, t0: Double, from: Anchor)?
    /// Видимая ширина крыла (для обрезки по краю острова) — пружина за шириной острова.
    @ObservationIgnored private var side: CGFloat = 16
    @ObservationIgnored private var sideV: CGFloat = 0
    @ObservationIgnored private(set) var frameNow = KFrame()
    /// Молния на рту (микрофон выключен) и когда кивнуть, застегнув её.
    @ObservationIgnored private var zip = MicZip()
    @ObservationIgnored private var zipNodAt: Double = -100

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.react(.wake) }
        }
        gameNext = Double.random(in: 45...120)
    }

    // MARK: Входы

    func observe(_ snap: BulkSnapshot) {
        guard manual == nil else { return }
        let old = lastSnap
        lastSnap = snap
        if snap.place != place { setPlace(snap.place) }
        base = baseMood(snap)
        if zip.follow(snap, at: T, calm: calm) { zipNodAt = T + MicZip.length }
        let quiet = (cur.m == .idle || cur.m == .micOff) && reactionEnd == nil
        if let e = BulkSnapshot.event(from: old, to: snap, idle: quiet), e != .timeUp { react(e) }
        // Наведение держится, пока курсор над островом.
        if cur.m == .hover, !snap.hovering, T - cur.t0 > 0.5 { finishReaction() }
        if reactionEnd == nil, cur.m != base { go(base) }
        interval = 1.0 / 60
    }

    /// Вызывается из обновления острова — частоту меняем не посреди него.
    func nudge() { DispatchQueue.main.async { [weak self] in if let self, self.interval > 0.25 { self.interval = 0.25 } } }

    func react(_ m: BulkMood) {
        guard Self.duration(m) != nil else { return }
        if m == .volume, cur.m == .volume, reactionEnd != nil { reactionEnd = T + 1.2; return }
        if let c = cool[m], c > T || (cur.m == m && reactionEnd != nil) { ackT = T; return }
        if reactionEnd != nil, Self.priority(cur.m) > Self.priority(m) {
            if !queue.contains(where: { $0.m == m }) { queue.append((m, T)) }
            return
        }
        if reactionEnd == nil, Self.priority(cur.m) > Self.priority(m), cur.m == .wait, m != .agentDone {
            // Агент ждёт ответа — это важнее; событие подождёт.
            if !queue.contains(where: { $0.m == m }) { queue.append((m, T)) }
            return
        }
        start(m)
        interval = 1.0 / 60
    }

    func preview(_ m: BulkMood) {
        manual = m
        queue = []
        cool = [:]
        settledOnce = []
        setPlace(.wing)
        if zip.preview(m, at: T, calm: calm) { zipNodAt = T + MicZip.length }
        if Self.duration(m) == nil {
            base = m
            reactionEnd = nil
            go(m)
            if m == .idle { gameNext = T + 2; game = nil }
        } else {
            start(m)
        }
        interval = 1.0 / 60
    }

    private func baseMood(_ s: BulkSnapshot) -> BulkMood {
        if s.timerFinished { return .timeUp }
        if s.base == .idle {
            if away { return .away }
            if Calendar.current.component(.hour, from: Date()) < 6 { return .night }
        }
        return s.base
    }

    private func setPlace(_ p: BulkPlace) {
        let was = place
        place = p
        if p != .hidden { vanished = false }
        guard was != p else { return }
        if was == .open { tour(nil) }
        switch (was, p) {
        case (.wing, .under): move = (.kap, T, A)
        case (.under, .wing), (.open, .wing), (.open, .under): move = (.hop, T, A)
        case (.wing, .open), (.under, .open), (.hidden, .open):
            // «Кап» в открытый остров; обход вкладок — один раз после запуска.
            move = (.drip, T, A)
            openT0 = T
            tourOn = !toured && !calm
            toured = true
        case (_, .hidden): move = (.hide, T, A)
        default:
            A = target(p == .wing ? (atPeek ? .peek : .wing) : .wing)
            AV = Anchor(x: 0, y: 0, s: 0)
            move = (.pop, T, A)
        }
        log.debug("place \(String(describing: p), privacy: .public)")
    }

    // MARK: Очередь событий

    static func duration(_ m: BulkMood) -> Double? {
        switch m {
        case .idle, .music, .timer, .think, .wait, .download, .night, .away, .timeUp, .micOff: nil
        case .hover: 30
        case .pause: 1.3
        case .next: 1.1
        case .breakTime: 2.6
        case .meet: 2.8
        case .agentDone: 2.6
        case .downloadDone: 3.4
        case .drag: 2.4
        case .shelf: 3.0
        case .charge: 3.2
        case .low20, .low: 4.5
        case .full: 2.2
        case .awake: 2.6
        case .notif: 3.6
        case .nod: 1.0
        case .volume: 1.2
        case .pods: 2.8
        case .wake: 4.8
        case .error: 3.6
        }
    }

    /// Ждёт ответа › время вышло › уведомление, ошибка, мало заряда › остальное › наведение.
    static func priority(_ m: BulkMood) -> Int {
        switch m {
        case .wait: 5
        case .timeUp: 4
        case .notif, .error, .low, .low20, .meet: 3
        case .hover: 1
        case .idle, .music, .timer, .think, .download, .night, .away, .micOff: 0
        default: 2
        }
    }

    /// Повтор раньше кулдауна проигрывается только кивком.
    private static func cooldown(_ m: BulkMood) -> Double? {
        switch m {
        case .error, .shelf, .wake, .agentDone: 6
        case .notif, .downloadDone, .meet: 8
        case .low, .low20: 10
        default: nil
        }
    }

    private func start(_ m: BulkMood) {
        // Если Клякса за камерой — сначала выкатывается (0,3 с), и только потом ключевой бит события.
        let lead = m != .hover && place == .wing && atPeek && !calm ? 0.3 : 0
        go(m, t0: T + lead)
        reactionEnd = T + lead + (Self.duration(m) ?? 0)
        if let c = Self.cooldown(m) { cool[m] = T + c }
        log.debug("react \(m.rawValue, privacy: .public)")
    }

    private func go(_ m: BulkMood, t0: Double? = nil) {
        let settled = settledOnce.contains(m) ? Self.reps(m).map { $0.0 * $0.1 } : nil
        blend = (cur, T, nil)
        cur = Run(m: m, t0: t0 ?? (T - (settled ?? 0)))
        if m != .idle { game = nil }
    }

    private func finishReaction() {
        reactionEnd = nil
        queue.removeAll { T - $0.at > 12 }
        if let i = queue.indices.max(by: { Self.priority(queue[$0].m) < Self.priority(queue[$1].m) }) {
            let n = queue.remove(at: i).m
            start(n)
        } else if let m = manual, Self.duration(m) != nil {
            start(m)
        } else {
            go(manual ?? base)
        }
    }

    /// Повторы: длина одного и сколько раз, дальше — тихая поза.
    private static func reps(_ m: BulkMood) -> (Double, Double)? {
        switch m {
        case .wait: (2.4, 3)
        case .timeUp: (2.6, 3)
        default: nil
        }
    }

    // MARK: Кадр

    func step(to date: Date) {
        // Часы идут по настоящему времени (до 1 с за кадр); пружины делят длинный кадр на подшаги.
        let dt = last.map { min(1, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        T += dt
        zip.step(T)
        if let e = reactionEnd, T >= e { finishReaction() }
        // Курсор только скользнул по острову (ушёл раньше 0,5 с) — наведение не держим 30 с.
        if manual == nil, cur.m == .hover, reactionEnd != nil, !lastSnap.hovering, T - cur.t0 > 0.5 { finishReaction() }
        games()
        ambient()
        if let r = Self.reps(cur.m), T - cur.t0 >= r.0 * r.1 { settledOnce.insert(cur.m) }
        settledOnce = settledOnce.filter { $0 == base || $0 == manual }

        var (r, key) = place == .open ? openPose(T - openT0) : run(cur, settled: settledFlag(cur))
        // Крыло занято или молния ещё едет (расстёгивается в подтверждении) — в крыле, не за камерой.
        if (!lastSnap.sideFree || zip.moving) && manual == nil { key = .wing }
        if alwaysInWing { key = .wing }
        // Смешивание поз 250 мс; импульсы нового состояния — сразу в полную силу, старого — гаснут.
        var imp = [r.ix, r.iy, r.isx, r.isy, r.ir]
        if let b = blend {
            let k = KMath.sg(T - b.at, 0, 0.25)
            if k < 1 {
                let (r0, _) = run(b.run, settled: false)
                let e = KMath.eio(k)
                let old = [r0.ix, r0.iy, r0.isx, r0.isy, r0.ir]
                imp = imp.indices.map { imp[$0] + old[$0] * (1 - e) }
                r = mix(r0, r, e)
            } else { blend = nil }
        }
        r.x += imp[0]; r.y += imp[1]; r.sx += imp[2]; r.sy += imp[3]; r.rot += imp[4]
        if T - ackT < 0.7 {
            let a = KMath.bump(T - ackT, 0, 0.7)
            r.y -= 2 * a; r.lx -= 2 * a
        }
        if [.pill, .wide, .half, .dot, .sly].contains(r.eye), !r.noBlink { r.open *= blink() }
        if calm || amp < 0.6 { soften(&r, k: calm ? 0.35 : 0.6) }
        // Молния на рту — поверх любой позы; застегнул — короткий кивок вниз.
        r.zip = zip.value
        if !calm, T - zipNodAt > 0, T - zipNodAt < 0.5 { r.y += 2.6 * CGFloat(KMath.bump(T - zipNodAt, 0, 0.5)) }

        // Якорь: пружина к «выглядывает» / «крыло» / «под островом» / «в полке», или явный путь перехода.
        let goal = target(key)
        var alpha: CGFloat = place == .hidden ? 0 : 1
        var thread: (CGPoint, CGPoint, CGFloat)?
        if let mv = move {
            let q = T - mv.t0
            switch mv.kind {
            case .kap: kap(q, mv.from, goal, &r, &thread)
            case .drip: kap(q, mv.from, goal, &r, &thread, open: true)
            case .hop: hop(q, mv.from, goal, &r)
            case .hide:
                let a = KMath.bump(q, 0, 0.14)
                r.isy -= 0.18 * a; r.sy -= 0.18 * a; r.sx += 0.12 * a
                alpha = 1 - CGFloat(KMath.sg(q, 0.1, 0.3))
                if q > 0.3 { move = nil }
            case .pop:
                let s = calm ? 1 : CGFloat(KMath.spr(q, 2.4, 0.35))
                alpha = CGFloat(KMath.sg(q, 0, 0.15))
                springAnchor(goal, dt: dt)
                A.s = goal.s * (0.55 + 0.45 * s)
                if q > 0.8 { move = nil }
            }
            if let m = move, m.kind == .kap || m.kind == .drip || m.kind == .hop {
                let len = m.kind == .hop ? 0.5 : 0.62
                if q >= len {
                    // Приземлились: шлепок со сплющиванием.
                    let k = CGFloat(KMath.kick(q - len, m.kind == .hop ? 3 : 2.2, 0.3))
                    r.sy -= (m.kind == .hop ? 0.22 : 0.26) * k; r.sx += 0.2 * k
                    A = goal; AV = Anchor(x: 0, y: 0, s: 0)
                    if q > len + 0.9 { move = nil }
                }
            }
        } else {
            springAnchor(goal, dt: dt)
        }
        if place == .under {
            // Висит на нити: капля покачивается, тело вытянуто в каплю.
            let settledUnder = move == nil || move?.kind != .kap
            if settledUnder {
                r.tear = max(r.tear, 0.42)
                A.x += 1.1 * CGFloat(sin(T * 1.3))
            }
            if thread == nil {
                let topY = A.y + A.s * (r.y - 47 * r.sy)
                thread = (CGPoint(x: A.x - A.s * 1, y: edge - 0.5), CGPoint(x: A.x + A.s * r.x, y: topY), 1.8)
            }
        }
        if place == .wing, move == nil { clamp(&r) }
        atPeek = place == .wing && key == .peek && abs(A.x - target(.peek).x) < 6

        // Видимая ширина крыла — для обрезки по краю острова.
        let sideT: CGFloat = place == .wing && key == .peek && lastSnap.sideFree ? Self.peekSide : 2 * wingHalf
        let want = sideT + (lastSnap.hovering && place == .wing ? 5 : 0)
        let sn = max(1, Int((dt * 60).rounded(.up))), sh = CGFloat(dt) / CGFloat(sn)
        for _ in 0..<sn {
            sideV += (-210 * (side - want) - 19 * sideV) * sh
            side += sideV * sh
        }
        let peekNow = place == .wing && key == .peek && !alwaysInWing
        if place != .hidden, peekNow != peeking {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.peeking != peekNow else { return }
                self.peeking = peekNow
                self.onLayout?()
            }
        }

        var f = KFrame()
        f.rig = r
        f.anchor = A
        f.alpha = alpha
        f.thread = thread
        f.clip = switch place {
        case .shelf: nil
        case .open: .notch(CGRect(x: -wingHalf - 2 * notchHalf, y: top, width: 2 * notchHalf, height: notchHeight))
        default: .wing(wingHalf, side, edge)
        }
        frameNow = f

        // Частота кадров: движение — 60, быстрые петли — 30, медленные — 15, только дыхание — 12,
        // за камерой (видна полоска 16 pt) — 4; моргание — 30.
        // Предметы (кольцо, табличка, ноты, «z») сами по себе не движение: разовые бывают только в реакциях,
        // а прыжки «время вышло» и «жду» до затихания считаются отдельно.
        let repeating = (cur.m == .wait || cur.m == .timeUp) && !settledFlag(cur)
        let moving = move != nil || blend != nil || (place == .open && T - openT0 < (tourOn ? 3.4 + Double(tabsNow?().count ?? 0) * Self.tourStep : 2.4)) || reactionEnd != nil || game != nil || repeating
            || abs(AV.x) + abs(AV.y) > 0.5 || abs(side - want) > 0.3 || T - ackT < 0.8 || zip.moving || T - zipNodAt < 0.5
        let loop: Bool = [.music, .think, .download].contains(cur.m) || (cur.m == .night && T - cur.t0 < 2.2)
        let slowLoop: Bool = cur.m == .timer || cur.m == .night
        // Разгон к морганию — на один текущий кадр вперёд, чтобы редкие кадры его не проскочили.
        let preRoll = interval + 0.03
        let blinkSoon = !r.noBlink && blinks.contains { T > $0 - preRoll && T < $0 + 0.17 }
        let peekOnly = place == .wing && key == .peek && atPeek && !alwaysInWing && lastSnap.sideFree
            && abs(side - Self.peekSide) < 0.3 && (cur.m == .idle || cur.m == .away)
        let wantI: Double = moving ? 1.0 / 60 : loop || blinkSoon ? 1.0 / 30 : slowLoop ? 1.0 / 15 : peekOnly ? 1.0 / 4 : 1.0 / 12
        if interval != wantI { DispatchQueue.main.async { [weak self] in if self?.interval != wantI { self?.interval = wantI } } }
        let gone = place == .hidden && move == nil && alpha < 0.01
        if vanished != gone { DispatchQueue.main.async { [weak self] in if self?.vanished != gone { self?.vanished = gone } } }
    }

    private func settledFlag(_ run: Run) -> Bool {
        guard let r = Self.reps(run.m) else { return false }
        return T - run.t0 >= r.0 * r.1
    }

    private func target(_ key: Key) -> Anchor {
        let floor = edge - 3
        switch place {
        case .under: return Anchor(x: 0, y: edge + 26, s: 0.36)
        case .open: return Anchor(x: openRight - 24, y: edge - 4, s: 0.5)
        case .shelf: return Anchor(x: 0, y: 12, s: 0.5)
        default: return key == .peek ? Anchor(x: -wingHalf - 1.5, y: floor, s: 0.4) : Anchor(x: 0, y: floor, s: 0.4)
        }
    }

    private func springAnchor(_ g: Anchor, dt: Double) {
        let K: CGFloat = calm ? 140 : 170, C: CGFloat = calm ? 2 * sqrt(140) : 2 * sqrt(170) * 0.6
        // Шаг интегрирования — не больше 1/60 с: длинный кадр делим на подшаги.
        let n = max(1, Int((dt * 60).rounded(.up))), h = CGFloat(dt) / CGFloat(n)
        for _ in 0..<n {
            AV.x += (-K * (A.x - g.x) - C * AV.x) * h; A.x += AV.x * h
            AV.y += (-K * (A.y - g.y) - C * AV.y) * h; A.y += AV.y * h
            AV.s += (-K * (A.s - g.s) - C * AV.s) * h; A.s += AV.s * h
        }
    }

    /// «Кап»: сжатие, потом тот же экземпляр становится каплей на чернильной нити и стекает под остров.
    private func kap(_ q: Double, _ W: Anchor, _ O: Anchor, _ r: inout KRig, _ thread: inout (CGPoint, CGPoint, CGFloat)?, open: Bool = false) {
        if calm {
            A = O
            return
        }
        if q < 0.14 {
            A = W
            let a = CGFloat(KMath.bump(q, 0, 0.14))
            r.isy -= 0.18 * a; r.sy -= 0.18 * a; r.sx += 0.12 * a; r.eye = .closed; r.mouth = .none
            return
        }
        guard q < 0.62 else { return }
        let u = CGFloat(KMath.sg(q, 0.14, 0.62))
        let e = CGFloat(KMath.eio(Double(u)))
        A = Anchor(x: KGeo.lerp(W.x, O.x, e), y: KGeo.lerp(W.y, O.y, u * u), s: KGeo.lerp(W.s, O.s, e))
        r.tear = max(min(1, u * 3) * (1 - CGFloat(KMath.sg(Double(u), 0.82, 1))), 0.42 * CGFloat(KMath.sg(Double(u), 0.82, 1)))
        r.sy = 1.1; r.sx = 0.95; r.eye = .closed; r.mouth = .none
        r.hl = KHand(x: -16, y: -9, b: 3); r.hr = KHand(x: 16, y: -9, b: -3); r.drop = false
        let topY = A.y + A.s * (r.y - 48.5 * r.sy)
        let body = CGPoint(x: A.x + A.s * r.x, y: topY)
        guard open else {
            thread = (CGPoint(x: max(W.x, -wingHalf + 4), y: edge - 0.5), body, KGeo.lerp(2.8, 1.8, u))
            return
        }
        // В открытый остров нить тянется из крыла, тончает и рвётся на 0,46 с; верх втягивается обратно.
        let a0 = CGPoint(x: max(W.x, -wingHalf + 4), y: W.y - 7)
        if q < 0.46 {
            thread = (a0, body, KGeo.lerp(2.8, 1.2, CGFloat(KMath.sg(q, 0.14, 0.46))))
        } else {
            let k = CGFloat(KMath.eo(KMath.sg(q, 0.46, 0.6)))
            let mid = CGPoint(x: KGeo.lerp(a0.x, body.x, 0.45), y: KGeo.lerp(a0.y, body.y, 0.45))
            if k < 1 { thread = (a0, CGPoint(x: KGeo.lerp(mid.x, a0.x, k), y: KGeo.lerp(mid.y, a0.y, k)), 2.8 * (1 - k * 0.6)) }
        }
    }

    // MARK: Открытый остров

    /// На полоске-лужице: шлепок, взмах левым щупальцем, один обход вкладок после запуска, дальше — тишина.
    private func openPose(_ q0: Double) -> (KRig, Key) {
        var r = KRig()
        breathe(&r, 1.8, 0.02)
        let q = CGFloat(q0) - 0.62
        typealias M = KMath
        func sg(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.sg(Double(x), Double(a), Double(b))) }
        func eo(_ x: CGFloat) -> CGFloat { CGFloat(M.eo(Double(x))) }
        func eio(_ x: CGFloat) -> CGFloat { CGFloat(M.eio(Double(x))) }
        func bump(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.bump(Double(x), Double(a), Double(b))) }
        r.lx = -1.2; r.ly = 0.4
        if q < 0.35 {
            r.eye = .wide; r.mouth = .o; r.mo = 0.8
            r.hl = mixH(r, H(-16, -9, 3), RL, eo(sg(q, 0, 0.3))); r.hr = mixH(r, H(16, -9, -3), RR, eo(sg(q, 0, 0.3)))
            r.da = sg(q, 0.1, 0.35) * 0.85
        } else if q < 2.1 {
            let s = (q - 0.35) * 12
            r.hl = H(-33 - 4 * sin(s), -46 - 2 * cos(s), 6); r.eye = .happy; r.mouth = .grin; r.blush = 0.45
        }
        var key: String?
        if tourOn, q0 > 2.9, let tabs = tabsNow?(), !tabs.isEmpty {
            let tq = q0 - 2.9, i = Int(tq / Self.tourStep)
            if i < tabs.count {
                let pq = CGFloat(tq.truncatingRemainder(dividingBy: Self.tourStep))
                let pt = eio(sg(pq, 0.1, 0.35)) * (1 - eio(sg(pq, 0.85, 1.1)))
                // Щупальце показывает в сторону вкладки (длина ограничена), глаза — туда же.
                let tab = wc(tabs[i].1.x, tabs[i].1.y)
                let sh = CGPoint(x: -22, y: -20)
                let d = CGPoint(x: tab.x - sh.x, y: tab.y - sh.y), L = max(1, hypot(d.x, d.y))
                let tip = H(sh.x + d.x / L * 30, sh.y + d.y / L * 30 - 4 * bump(pq, 0.35, 0.6), -5)
                r.hl = mixH(r, RL, tip, pt)
                r.lx = -1.2 + (d.x / L * 3.2 + 1.2) * pt; r.ly = 0.4 + (d.y / L * 2.4 - 0.4) * pt; r.rot = -4 * pt
                r.eye = pt > 0.5 ? .wide : .pill
                if pt > 0.3 { key = tabs[i].0 }
            } else if tourOn {
                tourOn = false
            }
        }
        tour(key)
        return (r, .wing)
    }

    private func tour(_ key: String?) {
        guard key != tourKey else { return }
        tourKey = key
        DispatchQueue.main.async { [weak self] in self?.onTour?(key) }
    }

    /// Обратно: капля остриём вверх прыгает в крыло и встаёт с пружинным «поп».
    private func hop(_ q: Double, _ O: Anchor, _ W: Anchor, _ r: inout KRig) {
        if calm { A = W; return }
        if q < 0.12 {
            A = O
            let a = CGFloat(KMath.bump(q, 0, 0.12))
            r.isy -= 0.16 * a; r.sy -= 0.16 * a; r.sx += 0.1 * a; r.eye = .closed
            return
        }
        guard q < 0.5 else { return }
        let u = CGFloat(KMath.sg(q, 0.12, 0.5)), e = CGFloat(KMath.eo(Double(u)))
        A = Anchor(x: KGeo.lerp(O.x, W.x, e), y: KGeo.lerp(O.y, W.y, 1 - (1 - u) * (1 - u)), s: KGeo.lerp(O.s, W.s, e))
        r.tear = 0.6 * sin(.pi * u); r.sy = 1.1; r.sx = 0.94; r.eye = .closed; r.mouth = .none
        r.hl = KHand(x: -12, y: -6, b: 4); r.hr = KHand(x: 12, y: -6, b: -4); r.drop = false
    }

    /// В закрытом острове ничего не поднимается выше 2,5 pt от края экрана: всё, что выше, отражается вниз.
    private func clamp(_ r: inout KRig) {
        let yl = (top + 2.5 - A.y) / A.s
        func fy(_ y: CGFloat, _ m: CGFloat) -> CGFloat { y - m < yl ? yl + m + (yl + m - y) * 0.4 : y }
        if r.y - 46 * r.sy < yl + 1 { r.y = yl + 1 + 46 * r.sy }
        let dyw = r.y + r.dy
        r.dy = fy(dyw, 2 * r.dr) - r.y
        for i in r.props.indices {
            let p = r.props[i], m = 8 * p.s, y = p.y + (p.rel ? r.y : 0)
            r.props[i].y = fy(y, m) - (p.rel ? r.y : 0)
        }
        for k in [\KRig.hl, \KRig.hr] {
            let h = r[keyPath: k], y = h.abs ? h.y : r.y + h.y, ny = fy(y, 3)
            r[keyPath: k].y = h.abs ? ny : ny - r.y
        }
    }

    private func mix(_ a: KRig, _ b: KRig, _ k: CGFloat) -> KRig {
        var o = k < 0.5 ? a : b
        let L = KGeo.lerp
        o.x = L(a.x, b.x, k); o.y = L(a.y, b.y, k); o.sx = L(a.sx, b.sx, k); o.sy = L(a.sy, b.sy, k); o.rot = L(a.rot, b.rot, k)
        o.lx = L(a.lx, b.lx, k); o.ly = L(a.ly, b.ly, k); o.open = L(a.open, b.open, k); o.blush = L(a.blush, b.blush, k)
        o.dx = L(a.dx, b.dx, k); o.dy = L(a.dy, b.dy, k); o.dr = L(a.dr, b.dr, k); o.da = L(a.da, b.da, k)
        o.fill = L(a.fill, b.fill, k); o.rimA = L(a.rimA, b.rimA, k); o.mo = L(a.mo, b.mo, k); o.tear = L(a.tear, b.tear, k)
        o.sag = L(a.sag, b.sag, k); o.glow = L(a.glow, b.glow, k)
        o.dc = a.dc.mix(b.dc, k)
        for kp in [\KRig.hl, \KRig.hr] {
            let P = habs(a, a[keyPath: kp]), Q = habs(b, b[keyPath: kp])
            o[keyPath: kp] = KHand(x: L(P.x, Q.x, k), y: L(P.y, Q.y, k), b: L(P.b, Q.b, k), f: k < 0.5 ? P.f : Q.f, abs: true)
        }
        return o
    }

    /// «Уменьшить движение» и «Тихо»: движение тела ×0,35, щупальца ближе к покою, без украшений.
    private func soften(_ r: inout KRig, k K: CGFloat) {
        for (kp, R) in [(\KRig.hl, RL), (\KRig.hr, RR)] {
            let h = r[keyPath: kp]
            let rel = h.abs ? CGPoint(x: h.x - r.x, y: h.y - r.y) : CGPoint(x: h.x, y: h.y)
            r[keyPath: kp] = KHand(x: R.x + (rel.x - R.x) * K, y: R.y + (rel.y - R.y) * K, b: KGeo.lerp(R.b, h.b, K), f: h.f)
        }
        r.x *= K; r.y *= K; r.rot *= K; r.sx = 1 + (r.sx - 1) * K; r.sy = 1 + (r.sy - 1) * K; r.sag *= K
        if !(r.dx > 0 && r.dx < 20 && r.dy > -12) { r.dx = min(33, max(29, r.dx)); r.dy = min(-36, max(-40, r.dy)); r.dropBack = false }
        if calm { r.props.removeAll { [.note, .spark, .dot, .z, .sweat, .ink, .ripple].contains($0.k) } }
    }

    /// Моргание раз в 3,5–5 с за 160 мс, в 15 % случаев — двойное.
    private func blink() -> CGFloat {
        while blinkAt < T + 6 {
            blinks.append(blinkAt)
            if Double.random(in: 0...1) < 0.15 { blinks.append(blinkAt + 0.3) }
            blinkAt += 3.5 + Double.random(in: 0...1.5)
        }
        blinks.removeAll { $0 < T - 0.5 }
        var o: CGFloat = 1
        for b in blinks {
            let p = (T - b) / 0.16
            if p > 0, p < 1 { o = min(o, 1 - CGFloat(sin(p * .pi))) }
        }
        return o
    }

    /// Игра раз в 45–120 с, только когда курсор и клавиатура молчат 4 с; не в «Тихо» и не при «Уменьшить движение».
    private func games() {
        let idleNow = cur.m == .idle && reactionEnd == nil && place == .wing
        if let g = game, !idleNow || T - g.t0 > g.g.length {
            game = nil
            gameNext = T + (manual == .idle ? 3 : Double.random(in: 45...120) * (amp > 1.2 ? 0.7 : 1))
        }
        guard idleNow, game == nil, !calm, amp >= 0.6, T >= gameNext else { return }
        let still = manual == .idle ? 99 : CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard still >= 4 else { return }
        game = (Game.allCases[gameIdx % Game.allCases.count], T)
        gameIdx += 1
    }

    /// Ночь — спит за камерой; долго без дела — дремлет; вернулся — потягушки.
    private func ambient() {
        guard manual == nil, T >= ambientAt else { return }
        ambientAt = T + 3
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if away, idle < 2 {
            away = false
            base = baseMood(lastSnap)
            react(.wake)
        } else if !away, idle > 300 {
            away = true
        }
        let want = baseMood(lastSnap)
        if want != base {
            base = want
            if reactionEnd == nil { go(want) }
        }
    }

    // MARK: Состояния

    private let RL = KHand(x: -36, y: -10), RR = KHand(x: 38, y: -13)
    private func H(_ x: CGFloat, _ y: CGFloat, _ b: CGFloat = -4, _ f: Bool = false) -> KHand { KHand(x: x, y: y, b: b, f: f) }
    private func habs(_ r: KRig, _ h: KHand) -> KHand { h.abs ? h : KHand(x: h.x + r.x, y: h.y + r.y, b: h.b, f: h.f, abs: true) }
    private func mixH(_ r: KRig, _ a: KHand, _ b: KHand, _ t: CGFloat) -> KHand {
        let L = KGeo.lerp
        if !a.abs, !b.abs { return KHand(x: L(a.x, b.x, t), y: L(a.y, b.y, t), b: L(a.b, b.b, t), f: t > 0.5 ? b.f : a.f) }
        let P = habs(r, a), Q = habs(r, b)
        return KHand(x: L(P.x, Q.x, t), y: L(P.y, Q.y, t), b: L(P.b, Q.b, t), f: t > 0.5 ? Q.f : P.f, abs: true)
    }
    /// Точка острова (pt от дома) → координаты фигуры.
    private func wc(_ X: CGFloat, _ Y: CGFloat) -> CGPoint { CGPoint(x: (X - A.x) / A.s, y: (Y - A.y) / A.s) }

    private func breathe(_ r: inout KRig, _ sp: CGFloat = 2.2, _ am: CGFloat = 0.025) {
        let t = CGFloat(T), b = sin(t * sp)
        r.sy = 1 + b * am; r.sx = 1 - b * am * 0.6; r.nub = t * 2.2
        r.dy = -38 + sin(t * 1.6) * 1.3; r.dx = 31 + cos(t * 1.1) * 0.9; r.da = 0.78 + 0.1 * sin(t * 2.6)
    }

    /// Куда смотрит курсор: −1…1 по обеим осям.
    private func mouse() -> CGPoint {
        guard let h = homeOnScreen else { return CGPoint(x: sin(T * 1.3) * 0.8, y: 0.5) }
        let m = NSEvent.mouseLocation
        var dx = m.x - h.x
        if mirrored { dx = -dx }
        let dy = h.y - m.y
        return CGPoint(x: min(1, max(-1, (dx - A.x) / 60)), y: min(1, max(-1, (dy - (A.y - 8)) / 30)))
    }

    private func run(_ run: Run, settled: Bool) -> (KRig, Key) {
        var r = KRig()
        var key: Key = .wing
        let t = CGFloat(max(0, T - run.t0)), TT = CGFloat(T)
        typealias M = KMath
        func sg(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.sg(Double(x), Double(a), Double(b))) }
        func eo(_ x: CGFloat) -> CGFloat { CGFloat(M.eo(Double(x))) }
        func eio(_ x: CGFloat) -> CGFloat { CGFloat(M.eio(Double(x))) }
        func spr(_ x: CGFloat, _ f: CGFloat = 1.8, _ z: CGFloat = 0.38) -> CGFloat { CGFloat(M.spr(Double(x), Double(f), Double(z))) }
        func kick(_ x: CGFloat, _ f: CGFloat = 3, _ z: CGFloat = 0.28) -> CGFloat { CGFloat(M.kick(Double(x), Double(f), Double(z))) }
        func bump(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.bump(Double(x), Double(a), Double(b))) }
        func pulse(_ hz: CGFloat) -> CGFloat { 0.5 + 0.5 * sin(TT * 6.283 * hz) }
        let L = KGeo.lerp
        func cl(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { max(a, min(b, v)) }

        switch run.m {
        case .idle:
            breathe(&r)
            key = .peek
            r.lx = 1.8; r.ly = -0.3
            if atPeek { r.rot = 3 }
            if let g = game { play(g.g, CGFloat(T - g.t0), &r, &key) }

        case .away:
            // Долгий простой: засыпает сидя за камерой, глаза-полукапсулы.
            breathe(&r, 1.1, 0.035)
            key = .peek
            r.eye = .half; r.open = 0.7; r.lx = 1.4; r.ly = 1.2; r.mouth = .flat; r.noBlink = true
            r.da = 0.5; r.rimA = 0.7; r.rot = 2

        case .hover:
            breathe(&r, 2.6, 0.02)
            let pre = t < 0.1 ? sin(.pi * t / 0.1) : 0, st = kick(t - 0.1, 2, 0.35)
            r.isy = -0.1 * pre + 0.09 * st; r.isx = 0.07 * pre - 0.05 * st; r.y = -3 * cl(spr(t - 0.1, 2, 0.35), 0, 1.2)
            let m = mouse()
            r.eye = .wide; r.lx = m.x * 3.2; r.ly = m.y * 2.4; r.rot = m.x * 4
            let ph = t.truncatingRemainder(dividingBy: 3.2), wv = sin(t * 12) * (ph < 1.2 ? sin(.pi * ph / 1.2) : 0)
            r.hl = mixH(r, RL, H(-30 - 2 * wv, -40, 6), eio(sg(t, 0.15, 0.45)))
            r.da = 1; r.dr = 3.6; r.mouth = .smile; r.blush = 0.2

        case .music:
            // Качается в такт, кончики по очереди барабанят по краю острова, ноты уплывают из капельки.
            let P: CGFloat = 0.536, ph = TT.truncatingRemainder(dividingBy: P) / P
            let lv = audio?().map { max($0.0, $0.1) } ?? 1
            let e = exp(-ph * 5) * (0.45 + 0.55 * lv)
            r.nub = TT * 6; r.sy = 1 - 0.07 * e + 0.012 * sin(TT * 2); r.sx = 1 + 0.05 * e; r.y = -2.2 * sin(ph * .pi) * (0.5 + 0.5 * lv)
            r.rot = 5 * sin(TT * .pi / P)
            let sL = max(0, sin(TT / P * .pi)), sR = max(0, -sin(TT / P * .pi))
            r.hl = H(-34, -3 - 9 * sL, -5); r.hr = H(36, -5 - 9 * sR, -5)
            if Int(TT / (P * 8)) % 3 == 2 { r.eye = .pill; r.lx = -2.6 } else { r.eye = .happy }
            r.mouth = .smile; r.blush = 0.3; r.dx = 31; r.dy = -38; r.dr = 3 + 1.1 * e; r.da = 0.75 + 0.25 * e
            for i in 0..<3 {
                let n = floor(TT / (2 * P)) - CGFloat(i), age = TT - n * 2 * P
                guard age <= 1.5 else { continue }
                r.props.append(KProp(k: .note, x: 34 + age * 10, y: -40 - age * 5 + sin(age * 5) * 2, s: 0.62 + age * 0.1,
                                     a: min(1, age * 6) * (1 - age / 1.5), rot: sin(age * 3) * 12,
                                     c: Int(n) % 2 == 0 ? KColor.mint : KColor.violet, rel: true))
            }

        case .pause:
            // Музыка встала: замирает, смотрит на обложку в соседнем крыле, капелька тускнеет.
            breathe(&r, 1.8, 0.02)
            let a = bump(t, 0, 0.18)
            r.isy = -0.1 * a; r.isx = 0.06 * a
            r.eye = t < 0.5 ? .wide : .pill; r.lx = -2.8 * eo(sg(t, 0.1, 0.4)); r.ly = 0.6
            r.mouth = t < 0.6 ? .o : .flat; r.mo = 0.7; r.da = L(0.85, 0.5, sg(t, 0.2, 0.8))
            r.hl = mixH(r, RL, H(-30, -18, 4), bump(t, 0.1, 1.1))

        case .next:
            // Смена трека: тело пружинит вбок, щупальца догоняют по инерции.
            breathe(&r)
            let k = kick(t, 2.4, 0.3), k2 = kick(t - 0.1, 2, 0.3)
            r.ix = 5 * k; r.ir = 7 * k; r.isx = 0.06 * k
            r.hl = H(-36 - 7 * k2, -10 + 2 * k2); r.hr = H(38 - 7 * k2, -13 + 2 * k2)
            r.eye = .happy; r.mouth = .smile; r.blush = 0.25
            if t < 1 { r.props = [KProp(k: .note, x: 32 + t * 14, y: -40 - t * 6, s: 0.7, a: (1 - t) * min(1, t * 6), c: KColor.mint, rel: true)] }

        case .timer:
            // Держит коралловое кольцо таймера, щурится на него, раз в 6 с слегка кивает.
            breathe(&r, 1.8, 0.02)
            r.open = 0.6; r.mouth = .flat
            r.y = 1.2 * bump(TT.truncatingRemainder(dividingBy: 6), 5.2, 5.7)
            var v: CGFloat = 0.6
            if manual == .timer { v = 1 - (t / 30).truncatingRemainder(dividingBy: 1) } else if let p = timerProgress?() { v = CGFloat(max(0, 1 - p)) }
            r.hr = H(22, -5, -5, true); r.lx = 2.4; r.ly = 2.4
            r.props = [KProp(k: .ring, x: 27, y: -10, s: 0.74, c: KColor.coral, v: v, rel: true)]
            r.dc = KColor.coral

        case .breakTime:
            // Перерыв: потягушки с зевком и довольные глаза-дуги.
            breathe(&r)
            let st = eio(sg(t, 0.2, 0.7)) * (1 - eio(sg(t, 1.3, 1.6)))
            r.sy = 1 + 0.17 * st; r.sx = 1 - 0.1 * st
            r.hl = mixH(r, RL, H(-16, -56, 6), st); r.hr = mixH(r, RR, H(16, -56, 6), st)
            if t > 0.4, t < 1.3 { r.eye = .line; r.mouth = .o; r.mo = 1.5 } else if t >= 1.3 { r.eye = .happy; r.mouth = .smile; r.blush = 0.35 }
            let k = kick(t - 1.6, 3, 0.3); r.isy = -0.12 * k; r.isx = 0.1 * k

        case .timeUp:
            // Время вышло: прыжок и янтарное кольцо — три раза, потом тихо держит кольцо до ответа.
            r.rim = .amber; r.dc = KColor.amber; r.nub = TT * 3
            if settled {
                breathe(&r, 1.6, 0.02)
                r.hl = H(-8, -42, 6); r.hr = H(8, -42, 6)
                r.props = [KProp(k: .ring, x: 0, y: -46, s: 0.78, c: KColor.amber, v: 1, rel: true)]
                r.eye = .pill; r.ly = -1.5; r.mouth = .o; r.mo = 0.6; r.drop = false
                break
            }
            breathe(&r)
            let q = t.truncatingRemainder(dividingBy: 2.6)
            r.nub = TT * 5
            let ant = bump(q, 0, 0.15), j = bump(q, 0.15, 0.6), kk = kick(q - 0.6, 2.6, 0.3)
            r.isy = -0.14 * ant + 0.1 * j - 0.18 * kk; r.isx = 0.1 * ant - 0.06 * j + 0.14 * kk; r.iy = -5.5 * j
            let sh = sin(q * 30) * bump(q, 0.2, 1.5)
            r.hl = H(-7 + sh, -44, 6); r.hr = H(7 + sh, -44, 6)
            r.props = [KProp(k: .dot, x: sh * 1.4, y: -48, a: 0.18 * pulse(0.8), c: KColor.amber, r: 9 * (0.8 + 0.2 * pulse(0.8)), rel: true, back: true),
                       KProp(k: .ring, x: sh * 1.4, y: -48, s: 0.8, rot: sh * 14, c: KColor.amber, v: 1, rel: true)]
            for i in 0..<4 {
                let age = q - 0.25 - CGFloat(i) * 0.06, an: CGFloat = [-0.25, 0.2, 3.4, 2.95][i]
                if age > 0, age < 0.6 {
                    r.props.append(KProp(k: .spark, x: cos(an) * (12 + age * 30), y: -46 + sin(an) * (6 + age * 10), s: 0.55 * (1 - age / 0.6), c: KColor.amber, rel: true))
                }
            }
            r.eye = .wide; r.ly = -2; r.mouth = q < 1.6 ? .o : .smile; r.mo = 1.1; r.drop = false

        case .meet:
            // Встреча через 5 минут: достаёт янтарную карточку и дважды стучит по ней.
            breathe(&r)
            r.dc = KColor.amber
            let out = eio(sg(t, 0.15, 0.5)) * (1 - eio(sg(t, 2.3, 2.7)))
            r.hr = mixH(r, RR, H(26, -26, -4, true), out)
            let tap = bump(t, 0.75, 0.95) + bump(t, 1.05, 1.25)
            r.hl = mixH(r, RL, H(14, -30 + 3 * tap, 5, true), eio(sg(t, 0.5, 0.7)) * (1 - eio(sg(t, 1.5, 1.8))))
            r.props = [KProp(k: .card, x: 26, y: -34, s: 0.55 * out, a: out, rot: -8 + 2 * tap, c: KColor.amber, rel: true)]
            r.eye = t > 0.6 && t < 1.5 ? .wide : .pill; r.lx = 2.4 * out; r.ly = -1.2 * out
            r.mouth = t > 0.7 && t < 1.4 ? .o : .smile; r.mo = 0.7

        case .think:
            // Агент думает: сиреневая капелька кружит по орбите (уходит за спину), кончик постукивает по подбородку.
            breathe(&r, 1.6, 0.02)
            r.rot = 2.5 * sin(TT * 1.1)
            let an = TT * 1.8
            r.dx = cos(an) * 40; r.dy = -31 + sin(an) * 5; r.dr = 3 + sin(an) * 0.5; r.dc = KColor.violet; r.da = 0.95; r.dropBack = sin(an) < 0
            r.lx = cos(an) * 2.4; r.ly = -1.4; r.mouth = .flat
            r.hr = H(9, -8 - 1.4 * abs(sin(TT * 5)), -6, true)
            r.props = (1...3).map { i in
                let a2 = an - CGFloat(i) * 0.3
                return KProp(k: .dot, x: cos(a2) * 40, y: -31 + sin(a2) * 5, a: 0.45 / CGFloat(i), c: KColor.violet, r: 1.3, rel: true, back: sin(a2) < 0)
            }

        case .wait:
            // Агент ждёт ответа: машет табличкой «!» три раза, потом статичная янтарная поза.
            r.rim = .amber; r.dc = KColor.amber; r.da = 1; r.nub = TT * 3
            if settled {
                breathe(&r, 1.6, 0.02)
                r.hr = H(28, -30, 6)
                r.props = [KProp(k: .sign, x: 33, y: -38, s: 0.78, c: KColor.amber, rel: true)]
                r.drop = false; r.eye = .pill; r.ly = 1; r.mouth = .flat
                break
            }
            let q = t.truncatingRemainder(dividingBy: 2.4), act = sg(q, 0.12, 0.25) * (1 - sg(q, 1.4, 1.6))
            let ant = bump(q, 0, 0.12), hopv = bump(q, 0.12, 0.5), kk = kick(q - 0.5, 2.8, 0.3)
            breathe(&r)
            r.isy = -0.12 * ant + 0.1 * hopv - 0.12 * kk; r.isx = 0.08 * ant - 0.05 * hopv + 0.1 * kk; r.iy = -5 * hopv
            let wv = sin(TT * 12)
            r.hl = mixH(r, RL, H(-24 + 3 * wv, -40, 6), act); r.hr = mixH(r, RR, H(26 - 3 * wv, -42, 6), act)
            r.eye = .wide; r.mouth = act > 0.5 ? .grin : .smile; r.mo = 0.8; r.drop = act < 0.5; r.ly = act > 0.5 ? -1 : 1.2
            if act > 0.05 { r.props = [KProp(k: .sign, x: r.hr.x + 4, y: r.hr.y - 8, s: 0.82 * act, rot: wv * 8, c: KColor.amber, rel: true)] }

        case .agentDone:
            // Агент закончил: гордо выпрямляется, руки в боки, вместо капельки — галочка.
            breathe(&r)
            let up = eio(sg(t, 0.05, 0.35))
            r.sy = 1 + 0.08 * up; r.sx = 1 - 0.04 * up
            r.iy = -2.4 * bump(t, 0.05, 0.4)
            r.hl = mixH(r, RL, H(-31, -12, -9), up); r.hr = mixH(r, RR, H(32, -13, -9), up)
            r.drop = false
            let pop = cl(spr(t - 0.1, 2.4, 0.4), 0, 1.15)
            r.props = [KProp(k: .check, x: 31, y: -38, s: 0.5 * pop, a: min(1, pop) * (1 - sg(t, 2.2, 2.6)), c: KColor.mint, rel: true)]
            r.eye = .happy; r.mouth = .grin; r.mo = 0.8; r.blush = 0.35
            if t > 2.2 { r.drop = true; r.da = 0.85 * sg(t, 2.2, 2.6) }

        case .download:
            // Загрузка идёт: смотрит на полоску в соседнем крыле и постукивает кончиком.
            breathe(&r)
            r.lx = -3.2; r.ly = 0.8; r.mouth = .flat
            r.hr = H(37, -13 - 2 * abs(sin(t * 6)), -4)
            r.y = 0.6 * abs(sin(t * 6))

        case .downloadDone:
            // Загрузка готова: файл едет из-под камеры к Кляксе, она ловит его, обнимает и гордо кивает.
            breathe(&r)
            let cx = -wingHalf - notchHalf
            let P0 = CGPoint(x: cx, y: place == .under ? edge - 2 : 2), P1 = CGPoint(x: cx * 0.5, y: place == .under ? edge + 24 : 12)
            let P2 = CGPoint(x: A.x - 12 * A.s, y: A.y - 14 * A.s)
            let f = sg(t, 0.15, 0.95), u = 1 - f
            let fp = CGPoint(x: u * u * P0.x + 2 * f * u * P1.x + f * f * P2.x, y: u * u * P0.y + 2 * f * u * P1.y + f * f * P2.y)
            r.lx = -3 * eo(sg(t, 0.05, 0.3)); r.ly = 1.4
            if t > 0.15, t < 0.95 {
                let p = wc(fp.x, fp.y)
                r.props = [KProp(k: .file, x: p.x, y: p.y, s: 0.62 / A.s * 0.4, rot: -25 * sin(f * 6.28))]
                r.eye = .wide
            }
            let tg = wc(P2.x, P2.y)
            var h = mixH(r, RL, KHand(x: tg.x, y: tg.y, b: -6, abs: true), eo(sg(t, 0.65, 0.92)))
            if t > 0.95 {
                let s = spr(t - 0.95, 1.4, 0.5)
                h = KHand(x: L(tg.x, -12, s), y: L(tg.y, -6, s), b: L(-6, 4, cl(s, 0, 1)), f: true, abs: true)
                let k2 = kick(t - 0.95, 2.6, 0.3); r.isy = -0.14 * k2; r.isx = 0.1 * k2
                r.props = [KProp(k: .file, x: h.x - 1, y: h.y - 3, s: L(1.3, 0.9, eo(sg(t, 0.95, 1.3))) * (1 - 0.12 * k2) * (1 - sg(t, 2.7, 3.2)),
                                 a: 1 - sg(t, 2.8, 3.2), rot: -10 * kick(t - 0.95, 2, 0.3), v: 1)]
                if t > 1.1, t < 2.7 { r.eye = .happy; r.blush = 0.5; r.mouth = .smile; r.hr = H(10, -7, -5, true) }
                if t > 1.6, t < 2.5 { let pr = bump(t, 1.6, 2.5); r.iy = -2.4 * pr; r.isy += 0.05 * pr; r.mouth = .grin; r.mo = 0.7 }
                if t > 2.7 { let e = eio(sg(t, 2.7, 3.3)); h = mixH(r, KHand(x: -12, y: -6, b: 4, f: true), RL, e); r.hr = mixH(r, H(10, -7, -5, true), RR, e) }
            }
            r.hl = h

        case .drag:
            // Файл тянут к острову: смотрит вниз, щупальце наготове.
            breathe(&r)
            let lk = eo(sg(t, 0.05, 0.3))
            r.ly = 3.4 * lk; r.lx = -2.4 * lk; r.eye = .wide; r.mouth = .o; r.mo = 0.6
            r.hl = mixH(r, RL, H(-34, -24, 5), eio(sg(t, 0.1, 0.4)))
            r.da = 1

        case .shelf:
            // Файл брошен на полку: щупальце выстреливает, хватает заместителя и пружиной утягивает к себе.
            breathe(&r)
            guard place == .shelf else {
                r.eye = .happy; r.blush = 0.35; r.iy = -2 * bump(t, 0, 0.4); r.mouth = .smile
                break
            }
            let drop = MigBrain.shelfDrop
            let tg = wc(drop.x + 2, drop.y - 3)
            r.ly = 3.4 * (1 - sg(t, 0.6, 0.9)); r.lx = L(-1.6, 1, sg(t, 0.6, 0.9)); if t < 0.4 { r.eye = .wide }
            if t < 0.35 {
                let land = spr(t, 3, 0.35)
                let p = wc(drop.x, drop.y - 3 * (1 - land))
                r.props = [KProp(k: .file, x: p.x, y: p.y, s: 0.66 * cl(land, 0, 1.1) / A.s * 0.4)]
            }
            var h = mixH(r, RL, KHand(x: tg.x, y: tg.y, b: -4, abs: true), eo(sg(t, 0.12, 0.35)))
            if t > 0.35 {
                let s = spr(t - 0.35, 1.4, 0.5)
                h = KHand(x: L(tg.x, -30, s), y: L(tg.y, -24, s), b: L(-4, 5, cl(s, 0, 1)), abs: true)
                let k2 = kick(t - 0.35, 2.6, 0.3); r.isy = -0.12 * k2; r.isx = 0.09 * k2
                r.props = [KProp(k: .file, x: h.x - 1, y: h.y - 5, s: L(1.65, 1.05, eo(sg(t, 0.35, 0.8))) * (1 - sg(t, 2.2, 2.6)),
                                 a: 1 - sg(t, 2.3, 2.6), rot: -8 * kick(t - 0.35, 2, 0.3))]
                if t > 0.8, t < 2.2 { r.eye = .happy; r.mouth = .grin; r.mo = 0.8; r.blush = 0.4 }
                if t > 2.2 { h = mixH(r, H(-30, -24, 5), RL, eio(sg(t, 2.2, 2.8))) }
            }
            r.hl = h

        case .charge:
            // Зарядка: тело наливается светом снизу вверх, глаза-дуги.
            breathe(&r, 2.2, 0.02)
            let f = eio(sg(t, 0.2, 2.6))
            r.fill = L(0.05, 0.82, f) * (1 - sg(t, 2.8, 3.2)); r.rimA = 0.6 + 0.4 * f; r.da = 0.6 + 0.4 * f; r.dr = 3 + 0.6 * f
            if t > 0.4 { r.eye = .happy; r.blush = 0.2 + 0.25 * f }
            r.props = [KProp(k: .bolt, x: 31, y: -46, s: 0.45 * eo(sg(t, 0.1, 0.4)) * (1 - sg(t, 2.6, 3)), c: KColor.green, rel: true)]

        case .full:
            // 100 %: отряхивается искрами, ободок зелёный.
            breathe(&r, 2.2, 0.02)
            r.fill = 0.96 * (1 - sg(t, 1.6, 2.2)); r.dc = KColor.green; r.da = 1; r.dr = 3.6
            r.ir = 8 * kick(t, 3.6, 0.22); r.nub = TT * (t < 0.8 ? 14 : 2.2)
            if t > 0.5 { r.rim = .green; r.mouth = .smile }
            r.eye = .happy; r.blush = 0.4
            for i in 0..<6 {
                let a: CGFloat = [-0.35, 0.1, 0.45, 2.7, 3.05, 3.5][i]
                if t > 0, t < 0.7 {
                    r.props.append(KProp(k: .spark, x: cos(a) * (28 + t * 30), y: -22 + sin(a) * (10 + t * 12), s: 0.5 * (1 - t / 0.7),
                                         c: i % 2 == 1 ? KColor.green : KColor.spark, rel: true))
                }
            }

        case .low, .low20:
            // Мало заряда: оседает и тускнеет, держит пустую батарейку, вздыхает.
            let deep = run.m == .low
            breathe(&r, 1.2, 0.03)
            r.sy *= 0.92; r.sx *= 1.05; r.rot = -3
            r.eye = .half; r.lx = 1.6; r.ly = 1.6; r.mouth = .wavy
            r.dc = deep ? KColor.red : KColor.amber; r.dr = 2.6; r.da = 0.45 + 0.3 * pulse(0.4); r.rimA = deep ? 0.45 : 0.6
            r.hl = H(-31, -2, -8); r.hr = H(24, -7, -2, true)
            r.props = [KProp(k: .battery, x: 28, y: -10, s: 0.8, rot: -8, c: deep ? KColor.red : KColor.amber, v: deep ? 0.1 : 0.2, rel: true)]
            let sw = sg(t.truncatingRemainder(dividingBy: 2.2), 1.2, 2), sigh = sin(.pi * sw)
            r.isy = -0.05 * sigh; r.isx = 0.03 * sigh
            if sw > 0, sw < 1 { r.props.append(KProp(k: .sweat, x: -22, y: -36 + sw * 8, s: 0.7, a: sin(.pi * sw), rel: true)) }

        case .awake:
            // Не давать спать: держит капельку как фонарик, глаза широко открыты.
            breathe(&r)
            let up = eio(sg(t, 0.05, 0.4)) * (1 - eio(sg(t, 2.1, 2.5)))
            r.hr = mixH(r, RR, H(24, -16, -4, true), up)
            r.dx = L(31, 24, up); r.dy = L(-38, -22, up); r.da = 1; r.dr = L(3.2, 3.9, up); r.dc = KColor.spark.mix(KColor.mint, 1 - up)
            if up > 0.3 {
                r.props = [KProp(k: .dot, x: r.dx + 3, y: r.dy - 3, a: 0.16 * up * (0.85 + 0.15 * pulse(0.6)), c: KColor.spark, r: 10, rel: true, back: true)]
            }
            r.eye = .wide; r.open = 1.08; r.noBlink = up > 0.3; r.mouth = .o; r.mo = 0.6

        case .notif:
            // «Хвать!»: замах, бросок, щупальце ловит карточку из острова и утягивает к себе, показывает и прячет.
            breathe(&r)
            let grabW = CGPoint(x: -wingHalf - 8, y: place == .under ? edge - 4 : -2)
            let tg = wc(grabW.x, grabW.y)
            let lk = eo(sg(t, 0.05, 0.25)) * (1 - sg(t, 1.0, 1.3))
            r.lx = -3 * lk; r.ly = -2 * lk; if t > 0.05, t < 0.7 { r.eye = .wide }
            let ant = eo(sg(t, 0.25, 0.45)) * (1 - sg(t, 0.45, 0.55))
            r.rot = -6 * ant; r.isx = -0.05 * ant; r.isy = 0.04 * ant
            var h: KHand
            if t < 0.45 { h = mixH(r, RL, H(-26, -8, 3), ant) }
            else if t < 0.7 { h = mixH(r, H(-26, -8, 3), KHand(x: tg.x, y: tg.y, b: 8, abs: true), eo(sg(t, 0.55, 0.7))) }
            else {
                let s = spr(t - 0.7, 1.5, 0.5)
                h = KHand(x: L(tg.x, -30, s), y: L(tg.y, -28, s), b: L(8, -5, cl(s, 0, 1)), abs: true)
            }
            if t > 3.0 { h = mixH(r, H(-30, -28, -5), RL, eio(sg(t, 3.0, 3.5))) }
            r.hl = h
            if t > 0.7 {
                let kc = kick(t - 0.7, 3, 0.3); r.isy -= 0.12 * kc; r.ir = 6 * kick(t - 0.7, 1.6, 0.35)
                let cs = L(0.25, 0.62, eo(sg(t, 0.7, 1.0))) * (1 - sg(t, 3.0, 3.6))
                r.props = [KProp(k: .card, x: h.x + 6, y: h.y - 8, s: cs, a: 1 - sg(t, 3.3, 3.6), rot: 6 - 8 * kick(t - 0.7, 2, 0.3))]
                if t > 0.75, t < 3.1 { r.dx = 40; r.dy = -20 }
                if t > 1.1, t < 3.0 { r.eye = .happy; r.mouth = .grin; r.mo = 0.8; r.blush = 0.4; r.iy = -1.2 * abs(sin((t - 1.1) * 5)) * (1 - sg(t, 2.1, 2.7)) }
            }

        case .nod:
            breathe(&r)
            let a = bump(t, 0, 0.7)
            r.y = 2.2 * a; r.eye = t > 0.1 && t < 0.8 ? .happy : .pill; r.mouth = .smile; r.blush = 0.2 * a

        case .volume:
            // Громкость / яркость: кончик крутит невидимую ручку, глаза растут или тускнеют с уровнем.
            breathe(&r)
            let v = CGFloat(manual == .volume ? 0.5 + 0.45 * sin(T * 2.4) : (lastSnap.volume ?? 0.5))
            let a = TT * 9
            r.hr = H(28 + 3 * cos(a), -22 + 3 * sin(a), -4)
            r.eye = v > 0.75 ? .wide : .pill; r.open = 0.55 + 0.5 * v; r.glow = 0.55 + 0.6 * v
            r.lx = 1.6; r.ly = -0.8; r.mouth = v > 0.6 ? .smile : .flat; r.da = 0.5 + 0.5 * v

        case .pods:
            // Наушники: прикладывает оба кончика к бокам головы и «слушает», глаза-дуги.
            breathe(&r)
            let on = eio(sg(t, 0.05, 0.35)) * (1 - eio(sg(t, 2.3, 2.7)))
            r.hl = mixH(r, RL, H(-24, -27, 6), on); r.hr = mixH(r, RR, H(25, -28, -6), on)
            r.rot = 3 * sin(TT * 2.4) * on
            r.eye = on > 0.5 ? .happy : .pill; r.mouth = .smile; r.blush = 0.3 * on
            if on > 0.05 {
                for (i, h) in [r.hl, r.hr].enumerated() {
                    r.props.append(KProp(k: .pod, x: h.x + (i == 0 ? -1 : 1), y: h.y, s: 1.05 * on, a: on, rot: i == 0 ? 15 : -15, rel: true))
                }
            }

        case .night:
            // Ночь: зевает, обнимает капельку-ночник и уходит спать за камеру; из щели — маленькие «z».
            breathe(&r, 1.1, 0.04)
            let inPeek = t > 3.6
            key = inPeek ? .peek : .wing
            r.rim = .violet; r.rimA = 0.55; r.dc = KColor.violet; r.da = 0.45 + 0.2 * pulse(0.18); r.dr = 3.4; r.noBlink = true
            if t < 1.4 {
                r.eye = t > 0.3 ? .line : .half; r.mouth = t > 0.3 ? .o : .flat; r.mo = L(0.6, 1.5, bump(t, 0.3, 1.4))
                r.isy = 0.08 * bump(t, 0.3, 1.3); r.hl = H(-20, -30 * bump(t, 0.3, 1.3) - 10, 4)
            } else {
                r.eye = .closed; r.mouth = .none; r.rot = inPeek ? 2 : -4
                let hug = eio(sg(t, 1.4, 2))
                r.hl = mixH(r, RL, H(9, -3, 5, true), hug); r.hr = mixH(r, RR, H(-6, -4, -5, true), hug)
                r.dx = L(31, inPeek ? 13 : 2, hug); r.dy = L(-38, -7, hug)
                r.props = (0..<3).map { i in
                    let age = (TT + CGFloat(i) * 1.2).truncatingRemainder(dividingBy: 3.6)
                    return KProp(k: .z, x: 18 + age * 7, y: -32 - age * 3, s: (0.5 + age * 0.1) * (inPeek ? 0.85 : 1), a: sin(.pi * age / 3.6) * 0.85, rot: -12, rel: true)
                }
            }

        case .wake:
            // Проснулся: глаза настежь, потягушки, отряхивается как мокрый пёс, машет.
            breathe(&r)
            let q = t
            if q < 0.6 {
                r.eye = .closed; r.mouth = .none; r.rim = .violet; r.rimA = 0.55; r.dc = KColor.violet
                r.hl = H(9, -3, 5, true); r.hr = H(-6, -4, -5, true); r.dx = 13; r.dy = -7; r.noBlink = true
                break
            }
            let pop = spr(q - 0.6, 3, 0.3)
            r.eye = q < 0.95 ? .wide : .pill; r.open = cl(pop, 0, 1.15); r.noBlink = q < 4
            let st = eio(sg(q, 0.75, 1.15)) * (1 - eio(sg(q, 1.45, 1.65)))
            r.sy = 1 + 0.17 * st; r.sx = 1 - 0.1 * st
            let kk = kick(q - 1.65, 3, 0.3); r.isy = -0.15 * kk; r.isx = 0.12 * kk
            let UL = H(-16, -56, 6), UR = H(16, -56, 6)
            r.hl = q < 1.1 ? mixH(r, H(9, -3, 5, true), UL, eio(sg(q, 0.7, 1.1))) : mixH(r, UL, RL, eio(sg(q, 1.5, 1.8)))
            r.hr = q < 1.1 ? mixH(r, H(-6, -4, -5, true), UR, eio(sg(q, 0.7, 1.1))) : mixH(r, UR, RR, eio(sg(q, 1.5, 1.8)))
            if q > 0.95, q < 1.45 { r.eye = .line; r.mouth = .o; r.mo = 1.6 }
            if q > 1.7, q < 2.7 {
                let s = q - 1.7
                r.ir = 9 * sin(s * 28) * exp(-s * 3); r.nub = TT * 16; if s < 0.6 { r.eye = .squint }
                for i in 0..<6 {
                    let age = q - 1.75, sd: CGFloat = i % 2 == 1 ? 1 : -1
                    if age > 0, age < 0.55 {
                        r.props.append(KProp(k: .dot, x: sd * (30 + age * 44 + CGFloat(i) * 2), y: -26 + CGFloat(i) * 2.4 - age * 8 + age * age * 30,
                                             a: 1 - age / 0.55, r: 1.5, rel: true))
                    }
                }
            }
            r.dc = q < 1.7 ? KColor.violet : KColor.mint; r.da = q < 1.7 ? 0.5 : 0.85
            r.dr = 3.2 + (q > 1.7 ? 1.6 * exp(-(q - 1.7) * 6) : 0)
            if q > 2.9, q < 4 { r.eye = .happy; r.mouth = .grin; r.hl = H(-30 - 3 * sin((q - 2.9) * 13), -40, 6) }

        case .micOff:
            // Микрофон выключен: выходит из-за камеры (молнию на рту должно быть видно) и сидит тихо, глаза-полукапсулы.
            breathe(&r, 1.6, 0.02)
            key = .wing
            r.eye = .half; r.open = 0.85; r.lx = 1.2; r.ly = 0.6; r.mouth = .flat; r.da = 0.6

        case .error:
            // Ошибка: вздрог назад в полную силу, глаза ><, красная табличка «!», потом виновато мотает головой.
            breathe(&r, 1.6, 0.02)
            r.rim = .red; r.dc = KColor.red
            let fl = bump(t, 0, 0.14), rec = t > 0.3 ? cl(spr(t - 0.3, 2.2, 0.45), 0, 1) : 0
            r.ix = 6 * fl; r.isy = 0.1 * fl - 0.05 * rec * (1 - sg(t, 0.6, 1)); r.isx = -0.08 * fl
            if t < 0.7 { r.eye = .squint; r.mouth = .wavy } else { r.eye = .dot; r.ly = 2.4; r.mouth = .frown }
            r.da = 0.55 + 0.25 * pulse(0.5)
            if t > 0.8, t < 2.2 { let s = t - 0.8; r.ir = 6 * sin(s * 14) * exp(-s * 1.6) }
            r.hl = H(-31, -1, -8); r.hr = H(33, -3, -8)
            let s2 = cl(spr(t - 0.05, 2.4, 0.4), 0, 1.2) * (1 - eio(sg(t, 1.8, 2.2)))
            if s2 > 0.02 { r.props = [KProp(k: .sign, x: 22, y: -46, s: 0.82 * s2, rot: 8 * kick(t - 0.05, 3, 0.3), c: KColor.red, rel: true)] }
            r.drop = s2 <= 0.3
        }
        return (r, key)
    }

    /// Середина выреза от его края, pt.
    @ObservationIgnored var notchHalf: CGFloat = 92

    /// Игры покоя: «Выглядывает», «Кап-кап», «Капелька», «Тук-тук». Всё — по горизонтали внутри крыла.
    private func play(_ g: Game, _ q: CGFloat, _ r: inout KRig, _ key: inout Key) {
        typealias M = KMath
        func sg(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.sg(Double(x), Double(a), Double(b))) }
        func eo(_ x: CGFloat) -> CGFloat { CGFloat(M.eo(Double(x))) }
        func eio(_ x: CGFloat) -> CGFloat { CGFloat(M.eio(Double(x))) }
        func spr(_ x: CGFloat, _ f: CGFloat, _ z: CGFloat) -> CGFloat { CGFloat(M.spr(Double(x), Double(f), Double(z))) }
        func kick(_ x: CGFloat, _ f: CGFloat, _ z: CGFloat) -> CGFloat { CGFloat(M.kick(Double(x), Double(f), Double(z))) }
        func bump(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(M.bump(Double(x), Double(a), Double(b))) }
        let L = KGeo.lerp
        switch g {
        case .look:
            key = q < 3.8 ? .wing : .peek; r.rot = 0
            let a = eio(sg(q, 0.7, 1)) * (1 - eio(sg(q, 1.6, 1.9))), b = eio(sg(q, 2, 2.3)) * (1 - eio(sg(q, 2.9, 3.2)))
            r.lx = -3.4 * a + 3.4 * b; r.ly = -0.6 * a; r.rot = -4 * a + 3 * b
            let pre = bump(q, 3.2, 3.32), hp = bump(q, 3.32, 3.62), k = kick(q - 3.62, 3, 0.35)
            r.iy = -5 * hp; r.isy = -0.08 * pre + 0.06 * hp - 0.08 * k; r.isx = 0.06 * pre - 0.03 * hp + 0.06 * k
            if q > 3.62, q < 4.2 { r.eye = .happy; r.blush = 0.3 }
        case .juggle:
            key = q < 4.7 ? .wing : .peek; r.rot = 0
            let up = eio(sg(q, 0.2, 0.6)) * (1 - eio(sg(q, 4.1, 4.5)))
            let hitR = bump(q, 0.72, 0.88) + bump(q, 2.92, 3.08), hitL = bump(q, 1.82, 1.98)
            r.hl = mixH(r, RL, H(-30, -30 + 3 * hitL, 3), up); r.hr = mixH(r, RR, H(34, -32 + 3 * hitR, -3), up)
            var x: CGFloat = 31, y: CGFloat = -38
            if q < 0.8 { let u = eio(sg(q, 0.3, 0.8)); x = L(31, 34, u); y = L(-38, -37, u) }
            else if q < 1.9 { let u = sg(q, 0.8, 1.9); x = L(34, -30, u); y = -37 - 14 * sin(.pi * u) }
            else if q < 3 { let u = sg(q, 1.9, 3); x = L(-30, 34, u); y = -35 - 14 * sin(.pi * u) }
            else { let u = eio(sg(q, 3, 3.8)); x = L(34, 31, u); y = -37 - 4 * sin(.pi * u) }
            r.dx = x; r.dy = y; r.lx = max(-2.8, min(2.8, x / 34 * 2.6)); r.ly = -2
            if q > 3.05, q < 3.9 { r.eye = .happy; r.blush = 0.35; r.mouth = .grin; r.mo = 0.8 }
        case .knock:
            key = q < 3.9 ? .wing : .peek; r.rot = 0
            let lean = eio(sg(q, 0.3, 0.8)) * (1 - eio(sg(q, 2.5, 3)))
            r.x = -4 * lean; r.rot = -7 * lean; r.lx = -3 * lean; r.ly = -1 * lean
            let reach = eio(sg(q, 0.6, 1)) * (1 - eio(sg(q, 2.1, 2.5))), tap = q > 1 && q < 1.7 ? abs(sin((q - 1) * 9)) : 0
            let tg = wc(-wingHalf + 2.5, top + 15 + 3 * tap)
            r.hl = mixH(r, RL, KHand(x: tg.x, y: tg.y, b: -5, abs: true), reach)
            if q > 1, q < 1.9 { r.eye = .wide; r.mouth = .o; r.mo = 0.7 }
            if q > 2.2, q < 3.6 {
                let s = (q - 2.2) * 12
                r.hr = H(26 + 3 * sin(s), -40, 6); r.dx = 42; r.dy = -22; r.eye = .wink; r.lx = -2.4; r.mouth = .grin; r.mo = 0.8; r.blush = 0.4
            }
        case .drip:
            let look = eio(sg(q, 0.4, 0.8)) * (1 - eio(sg(q, 2.9, 3.4)))
            r.lx = L(1.8, 3, look); r.ly = 2.6 * look
            r.sag = q < 1.9 ? 1.5 * eio(sg(q, 0.3, 1.6)) : 1.5 * (1 - spr(q - 1.9, 2.4, 0.3))
            if q > 1.9, q < 2.6 {
                r.eye = .wide
                r.props = [KProp(k: .ink, x: 32.4, y: L(2.6, 6, eo(sg(q, 1.9, 2.15))), a: 1 - sg(q, 2.1, 2.25), r: 1.5, rel: true),
                           KProp(k: .ripple, x: 33, y: 3.6, a: 1 - sg(q, 2.15, 2.6), w: L(2, 9, eo(sg(q, 2.1, 2.6))), rel: true)]
            }
            if q > 2.6, q < 3.6 { r.eye = .happy; r.blush = 0.25 }
        }
    }
}

// MARK: - Математика

enum KMath {
    static func sg(_ t: Double, _ a: Double, _ b: Double) -> Double { max(0, min(1, (t - a) / (b - a))) }
    static func eo(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
    static func eio(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    static func spr(_ t: Double, _ f: Double = 1.8, _ z: Double = 0.38) -> Double {
        t <= 0 ? 0 : 1 - exp(-z * 6.283 * f * t) * cos(6.283 * f * sqrt(1 - z * z) * t)
    }
    static func kick(_ t: Double, _ f: Double = 3, _ z: Double = 0.28) -> Double { t <= 0 ? 0 : exp(-z * 6.283 * f * t) * sin(6.283 * f * t) }
    static func bump(_ t: Double, _ a: Double, _ b: Double) -> Double { sin(.pi * sg(t, a, b)) }
}

// MARK: - Кадр и холст

struct KFrame {
    var rig = KRig()
    var anchor = KlyaksaBrain.Anchor(x: 0, y: 13, s: 0.4)
    var alpha: CGFloat = 1
    /// Нить: от края острова к макушке, толщина у острова.
    var thread: (CGPoint, CGPoint, CGFloat)?
    /// Обрезка: в закрытом острове — крыло (от дома до выреза, видимая ширина, нижний край) и всё под островом;
    /// в открытом — всё, кроме выреза камеры.
    enum Clip { case wing(CGFloat, CGFloat, CGFloat), notch(CGRect) }
    var clip: Clip?
}

enum KlyaksaPainter {
    /// `ctx` — в доме (уже отзеркален для левой стороны).
    static func draw(_ f: KFrame, in ctx: GraphicsContext) {
        guard f.alpha > 0.01 else { return }
        var c = ctx
        c.opacity = Double(f.alpha)
        switch f.clip {
        case .wing(let wh, let side, let edge):
            // Ничего не рисуется в вырезе камеры и за краем острова; под островом — можно (капля на нити).
            var p = Path()
            p.addPath(UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 10)).path(in: CGRect(x: -wh, y: -400, width: max(0, side), height: 400 + edge)))
            p.addRect(CGRect(x: -1000, y: edge, width: 2000, height: 1000))
            c.clip(to: p)
        case .notch(let n):
            var p = Path(CGRect(x: -1000, y: -1000, width: 2000, height: 2000))
            p.addRect(n)
            c.clip(to: p, style: FillStyle(eoFill: true))
        case nil:
            break
        }
        if let (a, b, w) = f.thread {
            c.fill(KGeo.thread(a, b, w, max(0.8, w * 0.55), sag: -1.5), with: .color(Color(hex: 0x23272F)))
            c.stroke(KGeo.thread(a, b, w, max(0.8, w * 0.55), sag: -1.5), with: .color(KColor.mint.color.opacity(0.35)), lineWidth: 0.4)
        }
        var fig = c
        fig.translateBy(x: f.anchor.x, y: f.anchor.y)
        fig.scaleBy(x: f.anchor.s, y: f.anchor.s)
        KPainter.draw(f.rig, scale: f.anchor.s, in: fig)
    }
}

struct KlyaksaCanvas: View {
    let brain: KlyaksaBrain
    let size: CGSize
    let home: CGPoint
    var paused = false

    var body: some View {
        TimelineView(.animation(minimumInterval: brain.interval, paused: paused)) { tl in
            Canvas { ctx, _ in
                brain.step(to: tl.date)
                var c = ctx
                c.translateBy(x: home.x, y: home.y)
                if brain.mirrored { c.scaleBy(x: -1, y: 1) }
                KlyaksaPainter.draw(brain.frameNow, in: c)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - Самопроверка

/// Раскадровка всех состояний Кляксы в PNG: остров ×4, пять моментов на состояние;
/// плюс переходы «Кап» под остров и прыжок обратно.
enum KlyaksaRender {
    static func sheet(to dir: URL, calm: Bool = false, left: Bool = false) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let moments: [Double] = [0.3, 0.9, 1.6, 2.4, 3.2]
        for m in BulkMood.allCases {
            let b = brain(calm: calm, left: left)
            b.preview(m)
            strip(b, moments: moments, title: m.title, left: left, to: dir.appendingPathComponent("\(m.rawValue).png"))
        }
        // Игры покоя: по одной на ленту.
        for (i, g) in KlyaksaBrain.Game.allCases.enumerated() {
            let b = brain(calm: calm, left: left)
            b.preview(.idle)
            b.debugGame(i)
            strip(b, moments: [0.5, 1.2, 2.0, 2.8, 3.6], title: "Игра \(g)", left: left, to: dir.appendingPathComponent("game-\(g).png"))
        }
        // «Кап» под остров и обратно.
        let b = brain(calm: calm, left: left)
        b.preview(.idle)
        strip(b, moments: [0.6, 0.85, 1.0, 1.15, 1.6], title: "Кап вниз", left: left, to: dir.appendingPathComponent("kap.png")) { t in
            if t >= 0.6 { b.debugPlace(.under) }
        }
        strip(b, moments: [0.15, 0.3, 0.45, 0.6, 1.2], title: "Обратно", left: left, to: dir.appendingPathComponent("hop.png")) { t in
            if t >= 0.01 { b.debugPlace(.wing) }
        }
    }

    private static func brain(calm: Bool, left: Bool) -> KlyaksaBrain {
        let b = KlyaksaBrain()
        b.calm = calm
        b.mirrored = left
        b.edge = 16
        b.top = -16
        b.wingHalf = 23
        b.notchHalf = 92
        return b
    }

    private static func strip(_ b: KlyaksaBrain, moments: [Double], title: String, left: Bool, to url: URL, each: ((Double) -> Void)? = nil) {
        let k: CGFloat = 4
        let cell = CGSize(width: 90 * k, height: 70 * k)
        var date = Date(timeIntervalSinceReferenceDate: 1000 + b.T)
        b.step(to: date)
        var sim = 0.0
        var images: [NSImage] = []
        for target in moments {
            while sim < target { date += 1.0 / 120; sim += 1.0 / 120; each?(sim); b.step(to: date) }
            let f = b.frameNow
            let view = Canvas { ctx0, size in
                var ctx = ctx0
                ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x24283A)))
                let home = CGPoint(x: size.width * (left ? 0.34 : 0.66), y: 16 * k)
                // Остров: вырез (тёмно-серым, чтобы было видно, что в нём ничего не рисуется) и крыло.
                let notchX = left ? home.x + 23 * k : home.x - 23 * k - 185 * k
                let side: CGFloat = { if case .wing(_, let s, _)? = f.clip { return s }; return 46 }()
                ctx.fill(Path(roundedRect: CGRect(x: left ? home.x - side * k + 23 * k : notchX, y: -20,
                                                  width: 185 * k + side * k, height: 32 * k + 20), cornerRadius: 10 * k), with: .color(.black))
                ctx.fill(Path(CGRect(x: notchX, y: 0, width: 185 * k, height: 32 * k)), with: .color(Color(hex: 0x111111)))
                var c = ctx
                c.translateBy(x: home.x, y: home.y)
                c.scaleBy(x: k, y: k)
                if left { c.scaleBy(x: -1, y: 1) }
                KlyaksaPainter.draw(f, in: c)
            }
            .frame(width: cell.width, height: cell.height)
            .overlay(alignment: .bottomLeading) {
                Text(images.isEmpty ? title : String(format: "%.2f с", target))
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).padding(8)
            }
            let r = ImageRenderer(content: view)
            r.scale = 1
            if let img = r.nsImage { images.append(img) }
        }
        let row = HStack(spacing: 0) { ForEach(0..<images.count, id: \.self) { Image(nsImage: images[$0]) } }
        let r = ImageRenderer(content: row)
        r.scale = 1
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}

extension KlyaksaBrain {
    /// Самопроверка: запустить игру покоя сейчас.
    func debugGame(_ i: Int) {
        let g = Game.allCases[i % Game.allCases.count]
        game = (g, T)
        gameNext = T + 999
    }
    /// Самопроверка: сменить место (крыло / под островом).
    func debugPlace(_ p: BulkPlace) {
        guard p != place else { return }
        lastSnap.place = p
        setPlace(p)
    }
}
