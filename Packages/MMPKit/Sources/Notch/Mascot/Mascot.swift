import AppKit
import Core
import SwiftUI

/// Настройки маскота острова.
enum MascotPrefs {
    static let enabledKey = "module.notch.mascot"
    static let levelKey = "module.notch.mascotLevel"
    static let sideKey = "module.notch.mascotSide"

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    /// 0 — тихо, 1 — обычно, 2 — живо.
    static var level: Int { UserDefaults.standard.object(forKey: levelKey) as? Int ?? 1 }
    static var amp: CGFloat { [0.25, 1, 1.3][max(0, min(2, level))] }
    /// Маскот живёт слева от выреза (иначе — справа). Общая настройка для любого персонажа.
    static var onLeft: Bool { UserDefaults.standard.string(forKey: sideKey) == "left" }
    static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

// MARK: - Остров

extension IslandModel {
    /// Бульк живёт в правом крыле закрытого острова (только на экранах с вырезом).
    var mascotOn: Bool { MascotPrefs.enabled && geometry.hasNotch && !geometry.detached }

    static let mascotSide: CGFloat = 46

    /// Ширина правого крыла, где сидит Бульк, пока остров закрыт.
    var mascotWing: CGFloat {
        guard let p = primary else { return Self.mascotSide }
        return max((stripWidth(p) - notch.width) / 2, IslandModel.liveSide)
    }

    /// Фон Булька — по главному процессу у челки.
    var mascotBase: BulkMood {
        switch primary {
        case .agentWaiting?: return .wait
        case .timer?: return .timer
        case .download?: return .download
        case .agentLive?:
            if case .done? = agents?.headline?.state { return .idle }
            return .think
        case .music?: return .music
        default: return .idle
        }
    }

    /// Где Бульк: в крыле, каплей под островом (крылья заняты событием) или спрятан.
    var mascotPlace: BulkPlace {
        guard mascotOn, visible else { return .hidden }
        switch content {
        case .idle: return .wing
        case .wings, .banner, .notification, .agent, .event, .downloaded, .offer: return .under
        default: return .hidden
        }
    }

    /// Какая реакция положена на это содержимое острова.
    var mascotReaction: BulkMood? {
        switch content {
        case .wings(let w):
            if w.kind == "volume" || w.kind == "brightness" { return .volume }
            if w.symbol == "battery.100.bolt" { return .full }
            if w.symbol == "bolt.fill", w.leading == "Заряд" { return .charge }
            if w.leading == "Низкий заряд" {
                if case .text(let t)? = w.trailing, let n = Int(t.filter(\.isNumber)), n <= 10 { return .low }
                return .low20
            }
            if w.symbol.contains("airpods") || w.symbol.contains("headphones") { return .pods }
            return .nod
        case .notification, .offer, .banner: return .notif
        case .agent(let n): return n.waiting ? nil : .agentDone
        case .event: return .meet
        case .downloaded: return .downloadDone
        default: return nil
        }
    }

    var mascotSnapshot: BulkSnapshot {
        var s = BulkSnapshot()
        s.place = mascotPlace
        s.base = mascotBase
        s.reaction = mascotReaction
        s.contentKey = "\(revision)·\(String(describing: content).prefix(60))"
        if case .wings(let w) = content, w.kind == "volume" || w.kind == "brightness" {
            switch w.trailing {
            case .meter(let v)?: s.volume = v
            default: s.volume = 0
            }
        }
        s.hasPlayer = player?.info != nil
        s.musicPlaying = live != nil
        s.trackKey = live?.trackKey ?? ""
        s.timerFinished = timer?.state == .finished
        if let t = timer, t.mode == .pomodoro, t.isActive { s.timerBreak = t.phase != .focus }
        s.downloading = !(downloads?.active.isEmpty ?? true)
        s.shelfCount = shelfCount
        s.awake = IslandExtras.shared.currentLive != nil
        s.dropArmed = dropArmed
        s.hovering = hovering
        return s
    }

    /// Подключает к мозгу живые источники (кольцо таймера, уровень загрузки, звук).
    func wireMascot() {
        bulk.timerProgress = { [weak self] in
            guard let t = self?.timer, t.isActive, t.state != .finished else { return nil }
            return t.progress(at: Date())
        }
        bulk.downloadProgress = { [weak self] in
            let items = self?.downloads?.active ?? []
            let known = items.compactMap(\.total).reduce(Int64(0), +)
            guard known > 0, items.allSatisfy({ $0.total != nil }) else { return nil }
            return min(Double(items.reduce(Int64(0)) { $0 + $1.bytes }) / Double(known), 1)
        }
        bulk.audio = {
            guard let b = AudioLevels.shared.current(), b.count >= 4 else { return nil }
            let l = CGFloat(max(b[0], b[1])), r = CGFloat(max(b[2], b[3]))
            return (min(1, 0.16 + l * 0.9), min(1, 0.16 + r * 0.9))
        }
    }
}

/// Слой Булька поверх острова: не перехватывает щелчки, живёт по своим часам.
struct BulkLayer: View {
    let model: IslandModel
    let ear: CGFloat
    let size: CGSize

    /// Холст: дом (бусина в крыле) стоит в точке `home`, места хватает на каплю под островом и эффекты.
    static let canvas = CGSize(width: 320, height: 170)
    static let home = CGPoint(x: 260, y: 46)

    var body: some View {
        let _ = model.tick
        let snap = model.mascotSnapshot
        let place = snap.place
        let homeY = model.notch.height / 2
        let fromEdge: CGFloat = place == .under ? ear + 44 : ear + model.mascotWing / 2
        // Слева — та же точка, отсчитанная от левого края острова.
        let fromRight = MascotPrefs.onLeft ? size.width + 2 * ear - fromEdge : fromEdge
        BulkCanvas(brain: model.bulk, pixelScale: 1, size: Self.canvas, home: Self.home, paused: place == .hidden)
            .offset(x: Self.canvas.width - Self.home.x - fromRight, y: homeY - Self.home.y)
            .allowsHitTesting(false)
            .onAppear {
                model.wireMascot()
                model.bulk.edge = size.height - homeY
                model.bulk.calm = MascotPrefs.calm
                model.bulk.amp = MascotPrefs.amp
                model.bulk.mirrored = MascotPrefs.onLeft
            }
            .onChange(of: snap, initial: true) { _, s in
                model.bulk.calm = MascotPrefs.calm
                model.bulk.amp = MascotPrefs.amp
                model.bulk.mirrored = MascotPrefs.onLeft
                model.bulk.edge = size.height - homeY
                model.bulk.observe(s)
            }
            .onChange(of: size.height) { _, h in model.bulk.edge = h - homeY }
    }
}

/// Холст с персонажем и эффектами. Частота кадров — по мозгу: реакция — 60 к/с, покой — 4 к/с.
struct BulkCanvas: View {
    let brain: BulkBrain
    let pixelScale: CGFloat
    let size: CGSize
    let home: CGPoint
    var paused = false

    var body: some View {
        TimelineView(.animation(minimumInterval: brain.active ? 1.0 / 60 : 0.25, paused: paused && !brain.active)) { tl in
            Canvas { ctx, _ in
                brain.step(to: tl.date)
                let f = brain.frame(pixelScale: pixelScale)
                guard f.opacity > 0.01 else { return }
                var world = ctx
                world.scaleBy(x: pixelScale, y: pixelScale)
                world.opacity = Double(f.opacity)
                let homeP = CGPoint(x: home.x / pixelScale, y: home.y / pixelScale)
                BulkFXPainter.drawWorld(brain.fx, now: brain.now, home: homeP, edge: brain.edge, bulk: f, in: world)
                var c = world
                c.translateBy(x: homeP.x + f.offset.x, y: homeP.y + f.offset.y)
                c.rotate(by: .degrees(Double(f.tilt)))
                c.scaleBy(x: f.scale, y: f.scale)
                BulkPainter.draw(f.pose, in: c)
                var fc = c
                if brain.mirrored { fc.scaleBy(x: -1, y: 1) }
                BulkFXPainter.drawLocal(brain.fx, now: brain.now, pose: f.pose, in: fc, mirror: brain.mirrored)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - Эффекты

enum BulkFXPainter {
    private static func phase(_ now: Double, period: Double, delay: Double = 0) -> Double {
        let t = (now - delay) / period
        return t - floor(t)
    }

    /// Петли и разовые эффекты в координатах персонажа.
    static func drawLocal(_ fx: BulkFX, now: Double, pose: BulkPose, in ctx: GraphicsContext, mirror: Bool = false) {
        let mint = BulkAccent.mint.halo, night = BulkAccent.night.halo, violet = BulkAccent.violet.halo
        let amber = BulkAccent.amber.halo, coral = BulkAccent.coral.halo
        for l in fx.loops {
            switch l {
            case .notes:
                for (dx, dy, d) in [(16.0, -5.0, 0.0), (18.0, 2.0, 0.8)] {
                    let u = phase(now, period: 1.6, delay: d)
                    let a = u < 0.15 ? u / 0.15 : 1 - (u - 0.15) / 0.85
                    var c = ctx
                    c.opacity = a
                    c.translateBy(x: dx + 9 * u, y: dy - 9 * u)
                    // Зеркалится место, но не сам значок.
                    if mirror { c.scaleBy(x: -1, y: 1) }
                    let n = BulkGeometry.note(x: 0, y: 0)
                    c.stroke(n.stem, with: .color(mint), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                    c.fill(n.heads, with: .color(mint))
                }
            case .zzz:
                for (dx, dy, s, d) in [(10.0, -8.0, 1.0, 0.0), (14.0, -11.0, 0.75, 0.9)] {
                    let u = phase(now, period: 1.8, delay: d)
                    var c = ctx
                    c.opacity = u < 0.25 ? u / 0.25 : 1 - (u - 0.25) / 0.75
                    c.translateBy(x: dx + 5 * u, y: dy + 2 - 10 * u)
                    c.scaleBy(x: (mirror ? -1 : 1) * (0.6 + 0.55 * u), y: 0.6 + 0.55 * u)
                    c.stroke(BulkGeometry.zee(x: 0, y: 0, s: s), with: .color(night),
                             style: StrokeStyle(lineWidth: 0.8 * s, lineCap: .round, lineJoin: .round))
                }
            case .bubbles:
                for (x, y, r, d) in [(11.0, -9.0, 1.2, 0.0), (14.0, -11.0, 1.7, 0.6), (17.0, -7.0, 1.0, 1.2)] {
                    let u = phase(now, period: 1.8, delay: d)
                    var c = ctx
                    c.opacity = u < 0.25 ? u / 0.25 : 1 - (u - 0.25) / 0.75
                    c.translateBy(x: x + 5 * u, y: y + 2 - 10 * u)
                    c.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)), with: .color(violet), lineWidth: 0.8)
                }
            case .rays:
                let u = phase(now, period: 0.6)
                var c = ctx
                c.opacity = u < 0.3 ? u / 0.3 : (u < 0.6 ? 1 : 1 - (u - 0.6) / 0.4)
                var p = Path()
                for (x0, y0, x1, y1) in [(15.0, -6.0, 19.0, -8.0), (16.0, 0.0, 20.5, 0.0), (15.0, 6.0, 19.0, 8.0),
                                         (-15.0, -6.0, -19.0, -8.0), (-16.0, 0.0, -20.5, 0.0), (-15.0, 6.0, -19.0, 8.0)] {
                    p.move(to: CGPoint(x: x0, y: y0)); p.addLine(to: CGPoint(x: x1, y: y1))
                }
                c.stroke(p, with: .color(amber), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            case .excl:
                guard phase(now, period: 0.5) < 0.5 else { continue }
                ctx.fill(Path(roundedRect: CGRect(x: 16, y: -12, width: 2, height: 5), cornerRadius: 1), with: .color(coral))
                ctx.fill(Path(ellipseIn: CGRect(x: 15.9, y: -6.1, width: 2.2, height: 2.2)), with: .color(coral))
            case .sweat:
                let u = phase(now, period: 1.6)
                var c = ctx
                c.opacity = u < 0.15 ? u / 0.15 : (u < 0.8 ? 1 : 1 - (u - 0.8) / 0.2)
                c.translateBy(x: -u, y: 11 * u * u)
                c.fill(BulkGeometry.drop(x: -14, y: -5, r: 1.3), with: .color(BulkInk.tear))
            case .mug:
                // Кружка в ложноножках над головой.
                var c = ctx
                c.translateBy(x: 0, y: -pose.ry - 6)
                let cup = Path(roundedRect: CGRect(x: -3.2, y: -3, width: 6.4, height: 5.6), cornerRadius: 1.4)
                c.fill(cup, with: .color(amber))
                c.stroke(Path(ellipseIn: CGRect(x: 2.4, y: -1.6, width: 3, height: 2.8)), with: .color(amber), lineWidth: 1)
                let u = phase(now, period: 1.4)
                var steam = Path()
                steam.move(to: CGPoint(x: -1, y: -4)); steam.addQuadCurve(to: CGPoint(x: -1, y: -8), control: CGPoint(x: 1, y: -6))
                c.opacity = 1 - u
                c.translateBy(x: 0, y: -2 * u)
                c.stroke(steam, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
            }
        }
        for (shot, born) in fx.shots {
            let a = now - born
            switch shot {
            case .tear:
                let u = min(1, a / 1.6)
                var c = ctx
                c.opacity = u < 0.15 ? u / 0.15 : (u < 0.8 ? 1 : 1 - (u - 0.8) / 0.2)
                c.translateBy(x: -u, y: 11 * u * u)
                c.fill(BulkGeometry.drop(x: -4.5, y: 4, r: 1.1), with: .color(BulkInk.tear))
            case .sparks:
                for (x, y, r, d) in [(-15.0, -6.0, 2.6, 0.0), (15.0, -8.0, 2.0, 0.12)] {
                    let u = (a - d) / 0.9
                    guard u > 0, u < 1 else { continue }
                    let k = u < 0.45 ? 1.35 * u / 0.45 : 1.35 * (1 - (u - 0.45) / 0.55)
                    var c = ctx
                    c.opacity = u < 0.45 ? 1 : 1 - (u - 0.45) / 0.55
                    c.translateBy(x: x, y: y)
                    c.rotate(by: .degrees(90 * u))
                    c.scaleBy(x: k, y: k)
                    c.fill(BulkGeometry.spark(x: 0, y: 0, r: r), with: .color(mint))
                }
            case .splash:
                let u = min(1, a / 0.6), e = 1 - pow(1 - u, 3)
                for (dx, dy) in [(-15.0, -6.0), (15.0, -7.0), (-13.0, 6.0), (14.0, 6.0)] {
                    var c = ctx
                    c.opacity = 1 - u
                    c.translateBy(x: dx * (0.55 + 0.45 * e), y: dy * (0.55 + 0.45 * e))
                    let d = BulkGeometry.drop(x: 0, y: 0, r: 1.2)
                    c.fill(d, with: .color(Color(hex: 0x0A0A0A)))
                    c.stroke(d, with: .color(BulkInk.bounce), lineWidth: 0.5)
                }
            case .fallDrop:
                let u = min(1, a / 1.2)
                var c = ctx
                c.opacity = u < 0.7 ? 1 : 1 - (u - 0.7) / 0.3
                c.translateBy(x: 0, y: pose.ry + 1 + 64 * u * u)
                let d = BulkGeometry.drop(x: 0, y: 0, r: 1.6)
                c.fill(d, with: .color(.black))
                c.stroke(d, with: .color(BulkInk.bounce), lineWidth: 0.5)
            case .fileIn:
                guard a < 1 else { continue }
                let u = a / 1, e = 1 - pow(1 - u, 3)
                let x = BulkGeometry.lerp(70, 0, e), y = BulkGeometry.lerp(80, pose.ry + 3, e) - sin(e * .pi) * 34
                let s = BulkGeometry.lerp(2.2, 1.2, e)
                let f = BulkGeometry.file(x: x, y: y, s: s)
                ctx.fill(f.sheet, with: .color(Color(hex: 0xEEF1F7)))
                ctx.fill(f.fold, with: .color(Color(hex: 0xC3CAD8)))
                ctx.stroke(f.lines, with: .color(Color(hex: 0x9AA3B5)), lineWidth: 0.6 * s)
            case .ripple:
                break
            }
        }
    }

    /// Эффекты в координатах острова: мятная волна по нижнему краю (зарядка).
    static func drawWorld(_ fx: BulkFX, now: Double, home: CGPoint, edge: CGFloat, bulk: BulkBrain.Frame, in ctx: GraphicsContext) {
        for (shot, born) in fx.shots where shot == .ripple {
            let u = min(1, (now - born) / 1.2), e = 1 - pow(1 - u, 2.2)
            let y = home.y + edge - 0.7, x0 = home.x + bulk.offset.x
            var c = ctx
            c.opacity = 1 - u
            for dir in [-1.0, 1.0] {
                let head = x0 + dir * (18 + 260 * e)
                var p = Path()
                p.move(to: CGPoint(x: head - dir * 18, y: y)); p.addLine(to: CGPoint(x: head, y: y))
                c.stroke(p, with: .color(BulkAccent.mint.halo), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
    }
}

// MARK: - Левое крыло

/// С Бульком правое крыло — сам Бульк, а «что» и цифры уходят в левое: обложка, время, проценты, значок агента.
struct MascotLeftWing: View {
    let model: IslandModel

    var body: some View {
        let side = model.mascotWing
        let left = MascotPrefs.onLeft
        HStack(spacing: 0) {
            // «Что» и цифры — в крыле напротив маскота.
            Group { if left { Color.clear } else { content } }.frame(width: side)
            Spacer(minLength: model.notch.width)
            Group { if left { content } else { Color.clear } }.frame(width: side)
        }
        .frame(height: model.notch.height)
    }

    @ViewBuilder private var content: some View {
        switch model.primary {
        case .music?:
            if let live = model.live {
                ArtworkView(info: live, size: 20, radius: 6, glow: false).offset(x: model.nudge * 0.6)
            }
        case .timer?:
            if let t = model.timer {
                TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                    let finished = t.state == .finished
                    Text(IslandTimer.format(t.remaining(at: ctx.date)))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(finished ? t.tint : Palette.textPrimary)
                        .contentTransition(.numericText(countsDown: true))
                }
            }
        case .download?:
            if let d = model.downloads {
                let items = d.active
                let known = items.compactMap(\.total).reduce(Int64(0), +)
                let got = items.reduce(Int64(0)) { $0 + $1.bytes }
                let p = items.allSatisfy({ $0.total != nil }) && known > 0 ? min(Double(got) / Double(known), 1) : nil
                Text(p.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? got.humanBytes)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        case .agentWaiting?, .agentLive?:
            if let s = model.agents?.headline { AgentMark(session: s, size: 17) }
        case .extra?:
            if let e = model.extraLive {
                Image(systemName: e.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(e.tint)
            }
        case .shelf?:
            HStack(spacing: 3) {
                Image(systemName: "tray.full.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(ModuleColor.notch.color)
                Text("\(model.shelfCount)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText())
            }
        case nil:
            EmptyView()
        }
    }
}

// MARK: - Настройки

/// Раздел «Маскот»: карточка персонажа с живым превью в полоске острова и кнопками всех реакций.
struct MascotSection: View {
    let onChange: () -> Void
    @AppStorage(MascotPrefs.enabledKey) private var enabled = true
    @AppStorage(MascotPrefs.levelKey) private var level = 1
    @AppStorage(MascotPrefs.sideKey) private var side = "right"
    @State private var brain = BulkBrain()
    @State private var mood: BulkMood = .idle
    @State private var zoom = false

    var body: some View {
        let tint = ModuleColor.notch.color
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Маскот")
            Card {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                        Text("Бульк").font(.system(size: 17, weight: .bold))
                        Text("живая капля туши острова").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        Spacer()
                        Toggle("Увеличить ×3", isOn: $zoom).toggleStyle(.checkbox).font(Typo.caption)
                    }
                    BulkStage(brain: brain, zoom: zoom, left: side == "left")
                    Text(caption).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        ForEach(BulkMood.groups, id: \.0) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.0.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6)
                                    .foregroundStyle(Palette.textSecondary.opacity(0.7))
                                FlowChips(items: group.1, selected: mood) { m in
                                    mood = m
                                    brain.calm = MascotPrefs.calm
                                    brain.amp = MascotPrefs.amp
                                    brain.preview(m)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, Spacing.s)
                toggleRow("Бульк в острове", "Живёт в правом крыле, сам работает индикатором: глаза-эквалайзер, кольцо таймера, уровень загрузки",
                          symbol: "drop.fill", tint: tint, isOn: $enabled)
                if enabled {
                    Row("Сторона", subtitle: "С какой стороны выреза живёт маскот. Обложка, время и проценты переезжают в крыло напротив") {
                        IconTile("arrow.left.and.right", color: tint, size: 28)
                    } trailing: {
                        Picker("", selection: $side) {
                            Text("Слева").tag("left"); Text("Справа").tag("right")
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Row("Реакции", subtitle: "Тихо — без прыжков и капель под островом. «Уменьшить движение» в macOS оставляет только глаза и цвет") {
                        IconTile("waveform.path", color: tint, size: 28)
                    } trailing: {
                        Picker("", selection: $level) {
                            Text("Тихо").tag(0); Text("Обычно").tag(1); Text("Живо").tag(2)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
            }
            .animation(Springs.control, value: enabled)
            .onChange(of: enabled) { _, _ in onChange() }
            .onChange(of: level) { _, _ in brain.amp = MascotPrefs.amp; onChange() }
            .onChange(of: side) { _, v in brain.mirrored = v == "left"; onChange() }
        }
        .onAppear {
            brain.calm = MascotPrefs.calm
            brain.amp = MascotPrefs.amp
            brain.mirrored = MascotPrefs.onLeft
            brain.preview(mood)
        }
    }

    private var caption: String {
        if let d = mood.duration { return "\(mood.title): реакция \(String(format: "%.1f", d).replacingOccurrences(of: ".", with: ",")) с, потом покой." }
        return "\(mood.title): держится, пока идёт событие."
    }

    private func toggleRow(_ title: String, _ subtitle: String, symbol: String, tint: Color, isOn: Binding<Bool>) -> some View {
        Row(title, subtitle: subtitle) {
            IconTile(symbol, color: tint, size: 28)
        } trailing: {
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

/// Полоска закрытого острова с Бульком в правом крыле — как у челки, в настоящем размере или ×3.
struct BulkStage: View {
    let brain: BulkBrain
    let zoom: Bool
    var left = false

    var body: some View {
        let k: CGFloat = zoom ? 3 : 1
        let notch = CGSize(width: 185, height: 32)
        let side = IslandModel.mascotSide
        let islandW = notch.width + 2 * side
        ZStack {
            LinearGradient(colors: [Color(hex: 0x3A3550), Color(hex: 0x1B2236)], startPoint: .topLeading, endPoint: .bottomTrailing)
            // Остров и Бульк в координатах ×k: дом — центр правого крыла.
            let stageW: CGFloat = zoom ? 560 : 420
            let homeX = stageW / 2 + (left ? -1 : 1) * (notch.width / 2 + side / 2) * k
            ZStack(alignment: .topLeading) {
                IslandShape(ear: 6 * k, bottom: 12 * k).fill(Color.black)
                    .frame(width: islandW * k + 12 * k, height: notch.height * k)
                    .position(x: stageW / 2, y: notch.height * k / 2)
                BulkCanvas(brain: brain, pixelScale: k, size: CGSize(width: stageW, height: 170 * (zoom ? 1.6 : 1)),
                           home: CGPoint(x: homeX, y: notch.height * k / 2))
                    .allowsHitTesting(false)
            }
            .frame(width: stageW, height: 170 * (zoom ? 1.6 : 1), alignment: .topLeading)
            .onAppear { brain.edge = notch.height / 2; brain.peekX = -14 }
        }
        .frame(maxWidth: .infinity)
        .frame(height: zoom ? 272 : 140)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

/// Кнопки состояний, переносятся по строкам.
struct FlowChips: View {
    let items: [BulkMood]
    let selected: BulkMood
    let pick: (BulkMood) -> Void

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items) { m in
                let on = m == selected
                Button { pick(m) } label: {
                    Text(m.title)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(on ? Color.black : Palette.textPrimary)
                        .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Простая раскладка «в строку с переносом».
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let d = s.sizeThatFits(.unspecified)
            if x > 0, x + d.width > maxW { x = 0; y += row + spacing; row = 0 }
            x += d.width + spacing
            row = max(row, d.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(maxW, widest), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let d = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + d.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(d))
            x += d.width + spacing
            row = max(row, d.height)
        }
    }
}

// MARK: - Самопроверка

/// Раскадровка всех состояний в PNG: полоска острова и Бульк ×4, пять моментов на состояние.
enum BulkRender {
    static func sheet(to dir: URL, calm: Bool = false, left: Bool = false) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let k: CGFloat = 4
        let cell = CGSize(width: 75 * k, height: 62 * k)
        let moments: [Double] = [0.15, 0.5, 1.0, 1.8, 2.6]
        for m in BulkMood.allCases {
            let b = BulkBrain()
            b.calm = calm
            b.mirrored = left
            b.edge = 16
            b.preview(m)
            var date = Date(timeIntervalSinceReferenceDate: 1000)
            b.step(to: date)
            var sim = 0.0
            var frames: [BulkBrain.Frame] = []
            var fxs: [(BulkFX, Double)] = []
            for target in moments {
                while sim < target { date += 1.0 / 120; sim += 1.0 / 120; b.step(to: date) }
                frames.append(b.frame(pixelScale: k))
                fxs.append((b.fx, b.now))
            }
            let view = HStack(spacing: 0) {
                ForEach(0..<frames.count, id: \.self) { i in
                    let f = frames[i], (fx, now) = fxs[i]
                    Canvas { ctx0, size in
                        var ctx = ctx0
                        ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x24283A)))
                        let home = CGPoint(x: size.width * (left ? 0.38 : 0.62), y: 16 * k)
                        var isl = ctx
                        isl.fill(Path(roundedRect: CGRect(x: left ? home.x - 30 * k : home.x - 150 * k, y: -20, width: 150 * k + 30 * k, height: 32 * k + 20),
                                      cornerRadius: 12 * k), with: .color(.black))
                        var world = ctx
                        world.scaleBy(x: k, y: k)
                        let hp = CGPoint(x: home.x / k, y: home.y / k)
                        BulkFXPainter.drawWorld(fx, now: now, home: hp, edge: 16, bulk: f, in: world)
                        var c = world
                        c.opacity = Double(f.opacity)
                        c.translateBy(x: hp.x + f.offset.x, y: hp.y + f.offset.y)
                        c.rotate(by: .degrees(Double(f.tilt)))
                        c.scaleBy(x: f.scale, y: f.scale)
                        BulkPainter.draw(f.pose, in: c)
                        var fc = c
                        if left { fc.scaleBy(x: -1, y: 1) }
                        BulkFXPainter.drawLocal(fx, now: now, pose: f.pose, in: fc, mirror: left)
                    }
                    .frame(width: cell.width, height: cell.height)
                    .overlay(alignment: .bottomLeading) {
                        Text(i == 0 ? m.title : String(format: "%.2f с", moments[i]))
                            .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).padding(8)
                    }
                }
            }
            let r = ImageRenderer(content: view)
            r.scale = 1
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(m.rawValue).png"))
            }
        }
    }
}
