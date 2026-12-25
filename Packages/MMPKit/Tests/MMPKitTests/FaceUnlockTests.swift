import CoreImage
import CoreML
import CryptoKit
import Foundation
import Testing
@testable import FaceUnlock

@Suite("Face Unlock") @MainActor
struct FaceUnlockTests {
    /// Отпечаток с заданным сходством с осью `axis`.
    private func print(_ like: Float, axis: Int = 0, noise: Int = 7) -> FacePrint {
        var v = [Float](repeating: 0, count: 128)
        v[axis] = like
        v[noise] = (1 - like * like).squareRoot()
        return FacePrint(v)!
    }

    private func frame(yaw: Double = 0, pitch: Double = 0, _ p: FacePrint? = nil, faces: Int = 1, size: Double = 0.4, quality: Float = 0.5) -> FaceFrame {
        FaceFrame(faces: faces, yaw: yaw, pitch: pitch, roll: 0, size: size, quality: quality, print: p ?? print(1))
    }

    @Test("Alignment brings a rotated, scaled and shifted face back to the template")
    func alignment() throws {
        let turn = CGAffineTransform(translationX: 300, y: 140).rotated(by: 0.4).scaledBy(x: 3.1, y: 3.1)
        let t = try #require(FaceAlign.transform(from: FaceAlign.template.map { $0.applying(turn) }))
        for q in FaceAlign.template {
            let p = q.applying(turn).applying(t)
            #expect(abs(p.x - q.x) < 0.01 && abs(p.y - q.y) < 0.01)
        }
        #expect(FaceAlign.transform(from: Array(repeating: .zero, count: 5)) == nil)
        // Глаза в шаблоне выше рта: ось y смотрит вверх.
        #expect(FaceAlign.template[0].y > FaceAlign.template[3].y)
    }

    @Test("Prints are normalized, broken ones are refused")
    func prints() {
        #expect(abs(FacePrint([3, 4])!.similarity(FacePrint([6, 8])!) - 1) < 1e-5)
        #expect(FacePrint([0, 0]) == nil)
        #expect(FacePrint([.nan, 1]) == nil)
        #expect(FacePrint([1, 0])!.similarity(FacePrint([1, 0, 0])!) == -1)
    }

    @Test("One lucky print does not make a match, disabled looks are ignored")
    func matcher() throws {
        let lucky = FaceLook(name: "a", prints: [print(1), print(0.1, axis: 2, noise: 9), print(0.1, axis: 3, noise: 10)])
        #expect(try #require(FaceMatcher.best(print(1), in: [lucky])).score < FaceMatcher.threshold)
        var mine = FaceLook(name: "b", prints: Array(repeating: print(0.9), count: 5))
        #expect(try #require(FaceMatcher.best(print(1), in: [lucky, mine])).look == mine.id)
        mine.enabled = false
        #expect(FaceMatcher.best(print(1), in: [mine]) == nil)
        #expect(FaceMatcher.best(print(1), in: []) == nil)
    }

    @Test("The verdict needs several frames and starts over when the face is gone")
    func verdict() {
        var v = FaceVerdict()
        for _ in 0 ..< 3 { v.add(0.9) }
        #expect(v.answer == .looking)
        v.add(0.9)
        #expect(v.answer == .you)
        v.add(nil)
        #expect(v.answer == .looking)
        for _ in 0 ..< 6 { v.add(0.1) }
        #expect(v.answer == .stranger)
        v = FaceVerdict()
        for s: Float in [0.9, 0.1, 0.9, 0.1, 0.9, 0.1] { v.add(s) }
        #expect(v.answer == .unsure)
        v = FaceVerdict()
        for _ in 0 ..< 6 { v.add(.nan) }
        #expect(v.answer != .you)
    }

    /// Голова повёрнута: вправо и вверх — глазами самого человека. Камера видит его незеркально, поэтому при
    /// повороте вправо нос на снимке уходит влево. Знак углов системы нам неизвестен — проверяем оба.
    private func head(right: Double, up: Double, sign: Double = 1, low: Double = 0) -> FaceFrame {
        var f = frame(yaw: sign * right, pitch: low + sign * up)
        f.noseX = 0.02 - right / 60
        f.noseY = 0.55 - up / 80
        return f
    }

    private func straight(_ e: inout FaceEnrollment, _ t: inout Double, sign: Double = 1, low: Double = 0) {
        for _ in 0 ..< FaceEnrollment.frontCount { t += 0.2; #expect(e.add(head(right: 0, up: 0, sign: sign, low: low), at: t) == .ok) }
    }

    @Test("Following the hints fills the whole ring, whatever the camera height and angle signs", arguments: [1.0, -1.0], [0.0, 15.0])
    func circle(sign: Double, low: Double) {
        var e = FaceEnrollment(), t = 0.0
        #expect(e.way == nil && e.isFront)
        straight(&e, &t, sign: sign, low: low)
        #expect(e.way == .up)
        let to: [FaceWay: (Double, Double)] = [.up: (0, 12), .upRight: (13, 8), .right: (20, 0), .downRight: (13, -8),
                                               .down: (0, -12), .downLeft: (-13, -8), .left: (-20, 0), .upLeft: (-13, 8)]
        var seen: [FaceWay] = [], steps = 0
        while let way = e.way, steps < 80 {
            if seen.last != way { seen.append(way) }
            // Цель всегда среди незажжённых делений.
            #expect(!e.target.isEmpty && e.target.allSatisfy { !e.lit[$0] })
            // Ведём голову через направление туда-сюда, как это делает человек.
            for d in [-0.35, -0.15, 0.0, 0.15, 0.35] {
                let (r, u) = to[way]!, c = cos(d), s = sin(d)
                let x = r / 13, y = u / 8
                t += 0.2
                #expect(e.add(head(right: (x * c + y * s) * 1.3 * 13, up: (y * c - x * s) * 1.3 * 8, sign: sign, low: low), at: t) == .ok)
            }
            steps += 1
        }
        #expect(e.done && e.enough)
        #expect(Array(seen.prefix(8)) == FaceWay.allCases)
        #expect(e.prints.count >= 16)
    }

    @Test("Turning right lights the right side of the ring, up lights the top")
    func sides() {
        var e = FaceEnrollment(), t = 0.0
        straight(&e, &t)
        _ = e.add(head(right: 5, up: 0), at: t + 1)
        #expect(e.count == 0)
        for i in 0 ..< 3 { _ = e.add(head(right: 20, up: 0), at: t + 2 + Double(i) * 0.2) }
        #expect(e.lit[12] && !e.lit[36] && e.aim.x > 1)
        for i in 0 ..< 3 { _ = e.add(head(right: 0, up: 12), at: t + 3 + Double(i) * 0.2) }
        #expect(e.lit[0] && !e.lit[24])
        #expect(e.add(head(right: 60, up: 0), at: t + 4) == .back)
        #expect(!e.done && !e.enough)
    }

    @Test("A trembling nose does not throw the lines from side to side", arguments: [1.0, -1.0])
    func steady(sign: Double) {
        var e = FaceEnrollment(), t = 0.0
        straight(&e, &t, sign: sign)
        for (r, u) in [(0.0, 12.0), (20.0, 0.0)] { for _ in 0 ..< 4 { t += 0.2; _ = e.add(head(right: r, up: u, sign: sign), at: t) } }
        // Голова медленно возвращается справа налево, а кончик носа прыгает на каждом кадре.
        var last = CGPoint(x: 20 / 13, y: 0)
        for i in 0 ... 40 {
            t += 0.03
            var f = head(right: 20 - Double(i), up: 5, sign: sign)
            f.noseX += i % 2 == 0 ? 0.3 : -0.3
            f.noseY += i % 2 == 0 ? -0.2 : 0.2
            _ = e.add(f, at: t)
            if i > 0 { #expect(hypot(e.aim.x - last.x, e.aim.y - last.y) < 0.1) }
            last = e.aim
        }
        #expect(last.x < -1 && last.y > 0.5)
    }

    @Test("Nose position follows the head in the face's own axes, even when the head is tilted")
    func nose() {
        let p = FaceAlign.template
        let a = FaceEngine.nose(p)
        #expect(a.y > 0.4 && a.y < 0.7 && abs(a.x) < 0.05)
        let b = FaceEngine.nose(p.map { $0.applying(CGAffineTransform(rotationAngle: 0.5).scaledBy(x: 3, y: 3)) })
        #expect(abs(a.x - b.x) < 1e-6 && abs(a.y - b.y) < 1e-6)
    }

    @Test("Enrollment refuses another person, a crowd, a far and a dark face, and too frequent frames")
    func enrollmentRefuses() {
        var e = FaceEnrollment()
        #expect(e.add(frame(faces: 0), at: 0) == .noFace)
        #expect(e.add(frame(faces: 2), at: 0) == .manyFaces)
        #expect(e.add(frame(size: 0.1), at: 0) == .closer)
        #expect(e.add(frame(quality: 0.01), at: 0) == .dark)
        #expect(e.add(frame(yaw: 25), at: 0) == .straight)
        #expect(e.prints.isEmpty)
        _ = e.add(frame(), at: 1)
        _ = e.add(frame(), at: 1.01)
        #expect(e.prints.count == 1)
        #expect(e.add(frame(print(0.05, axis: 4)), at: 2) == .stranger)
        #expect(e.prints.count == 1)
        var t = 3.0
        while e.isFront { t += 0.2; _ = e.add(frame(), at: t) }
        var other = head(right: 20, up: 0)
        other.print = print(0.05, axis: 4)
        for i in 0 ..< 3 { _ = e.add(other, at: t + 1 + Double(i) * 0.2) }
        #expect(e.add(other, at: t + 2) == .stranger)
        #expect(e.count == 0)
    }

    // MARK: Внимание и живость

    private struct Scene { var yaw = 0.0, pitch = 0.0, nose = 0.02, eyes = 0.3, framed = false, print: FacePrint? = nil }

    /// 15 кадров в секунду по сценарию; возвращает последнее состояние и все встреченные.
    private func play(_ g: inout FaceGate, from t0: Double = 0, seconds: Double, _ f: (Double) -> Scene) -> Set<String> {
        var seen: Set<String> = []
        for i in 0 ..< Int(seconds * 15) {
            let t = Double(i) / 15, s = f(t)
            var x = frame(yaw: s.yaw, pitch: s.pitch, s.print)
            // Точки лица всегда немного дрожат.
            let tremble = sin(Double(i) * 12.9898) * 0.012
            x.noseX = s.nose + tremble; x.eyes = s.eyes * (1 + tremble * 4); x.framed = s.framed
            seen.insert("\(g.add(x, at: t0 + t))")
        }
        return seen
    }

    private var mine: [FaceLook] { [FaceLook(name: "a", prints: Array(repeating: print(1), count: 5), eyes: 0.3)] }
    private func blink(_ t: Double) -> Double { (1.0 ..< 1.2).contains(t) ? 0.08 : 0.3 }

    @Test("The owner who blinks is let in, a still picture never is")
    func blinkOpens() {
        var g = FaceGate(looks: mine, attention: true)
        _ = play(&g, seconds: 2) { Scene(eyes: self.blink($0)) }
        #expect(g.state == .open)
        g = FaceGate(looks: mine, attention: true)
        #expect(!play(&g, seconds: 20) { _ in Scene() }.contains("open"))
        #expect(g.state == .waiting)
    }

    @Test("Turning a real head shows depth, turning a flat photo does not", arguments: [1.0, -1.0])
    func depth(sign: Double) {
        var g = FaceGate(looks: mine, attention: true)
        _ = play(&g, seconds: 2) { let y = sin($0 * 3) * 9; return Scene(yaw: y, nose: 0.02 + sign * y / 100) }
        #expect(g.state == .open)
        g = FaceGate(looks: mine, attention: true)
        #expect(!play(&g, seconds: 20) { Scene(yaw: sin($0 * 3) * 14, pitch: sin($0 * 2) * 8) }.contains("open"))
        // Кивок прикрывает глаза на снимке, но это не моргание.
        g = FaceGate(looks: mine, attention: true)
        #expect(!play(&g, seconds: 10) { let p = sin($0 * 5) * 15; return Scene(pitch: p, eyes: p > 10 ? 0.12 : 0.3) }.contains("open"))
    }

    @Test("A frame around the face means a photo even if it blinks like a video")
    func frameMeansPhoto() {
        var g = FaceGate(looks: mine, attention: true)
        let seen = play(&g, seconds: 3) { Scene(eyes: self.blink($0), framed: Int($0 * 15) % 3 == 0) }
        #expect(!seen.contains("open") && g.state == .photo)
    }

    @Test("A stranger's blink does not count for the owner's photo shown next")
    func swap() {
        var g = FaceGate(looks: mine, attention: false)
        _ = play(&g, seconds: 2) { Scene(eyes: self.blink($0), print: self.print(0.1, axis: 5)) }
        #expect(g.state == .stranger)
        #expect(!play(&g, from: 2, seconds: 5) { _ in Scene() }.contains("open"))
    }

    @Test("Attention: closed eyes and a turned head are refused, and only while the switch is on")
    func attention() {
        for (scene, name) in [(Scene(eyes: 0.08), FaceGate.State.closed), (Scene(yaw: 30, nose: 0.3), .away)] {
            var g = FaceGate(looks: mine, attention: true)
            _ = play(&g, seconds: 2) { Scene(eyes: self.blink($0)) }
            #expect(g.state == .open)
            _ = play(&g, from: 2, seconds: 1) { _ in scene }
            #expect(g.state == name)
            g = FaceGate(looks: mine, attention: false)
            _ = play(&g, seconds: 2) { Scene(eyes: self.blink($0)) }
            _ = play(&g, from: 2, seconds: 1) { _ in scene }
            #expect(g.state == .open)
        }
    }

    @Test("Only a whole outline in front of the neck is a photo frame")
    func outline() {
        let face = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.25)
        func quad(_ r: CGRect) -> [CGPoint] { [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.minY)] }
        #expect(FaceLiveness.isFrame(quad(CGRect(x: 0.35, y: 0.25, width: 0.3, height: 0.5)), around: face))
        // Окно или картина за спиной: нижний край выше подбородка.
        #expect(!FaceLiveness.isFrame(quad(CGRect(x: 0.2, y: 0.45, width: 0.6, height: 0.5)), around: face))
        // Дверь во весь кадр и рамка сбоку от лица.
        #expect(!FaceLiveness.isFrame(quad(CGRect(x: 0.1, y: 0.02, width: 0.8, height: 0.95)), around: face))
        #expect(!FaceLiveness.isFrame(quad(CGRect(x: 0.05, y: 0.2, width: 0.3, height: 0.5)), around: face))
    }

    // MARK: Правила разблокировки

    @Test("Five misses, two days or a refused password leave only the password and Touch ID")
    func policy() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var p = FacePolicy(hand: t)
        #expect(p.allows(t))
        for _ in 0 ..< 4 { p.missed() }
        #expect(p.allows(t))
        p.missed()
        #expect(!p.allows(t))
        p.unlocked(.hand, now: t)
        #expect(p.allows(t.addingTimeInterval(47 * 3600)))
        #expect(!p.allows(t.addingTimeInterval(48 * 3600)))
        #expect(!p.allows(t.addingTimeInterval(-60)))
        // Лицо двое суток не продлевает, и «непонятно кто» — тоже.
        for how in [FacePolicy.Opened.face, .unclear] {
            p.unlocked(how, now: t.addingTimeInterval(40 * 3600))
            #expect(!p.allows(t.addingTimeInterval(49 * 3600)))
        }
    }

    @Test("Two days are counted from the last password across restarts of the app and of the Mac")
    func lastHand() {
        let now = Date(timeIntervalSince1970: 1_000_000), boot = now.addingTimeInterval(-60 * 3600), saved = now.addingTimeInterval(-50 * 3600)
        // Перезапуск приложения отсчёт не обнуляет.
        #expect(!FacePolicy(hand: FacePolicy.lastHand(saved: saved, boot: boot, now: now)).allows(now))
        // Mac включили позже — пароль ввели тогда.
        #expect(FacePolicy.lastHand(saved: saved, boot: now.addingTimeInterval(-60), now: now) == now.addingTimeInterval(-60))
        #expect(FacePolicy.lastHand(saved: nil, boot: boot, now: now) == boot)
        #expect(FacePolicy.lastHand(saved: now.addingTimeInterval(3600), boot: boot, now: now) == boot)
    }

    @Test("A photo cannot be tried forever: ten searches with a face and no answer end it")
    func vain() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var p = FacePolicy(hand: t)
        for _ in 0 ..< 9 { p.searchedInVain() }
        #expect(p.allows(t))
        p.searchedInVain()
        #expect(!p.allows(t))
        p.unlocked(.hand, now: t)
        #expect(p.allows(t))
        // Ворота помнят, было ли в кадре лицо.
        var g = FaceGate(looks: mine, attention: true)
        _ = g.add(frame(faces: 0), at: 0)
        #expect(!g.sawFace)
        _ = play(&g, seconds: 1) { _ in Scene() }
        #expect(g.sawFace && g.state == .waiting)
    }

    @Test("The owner across the room does not open the Mac for the person at the keyboard")
    func farAway() {
        var g = FaceGate(looks: mine, attention: true)
        for i in 0 ..< 60 {
            var f = frame(size: 0.12)
            f.eyes = blink(Double(i) / 15)
            _ = g.add(f, at: Double(i) / 15)
        }
        #expect(g.state == .looking && !g.sawFace)
    }

    @Test("A wrong password is typed once per lock, and after two locks only a new one helps")
    func wrongPassword() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var p = FacePolicy(hand: t)
        p.passwordFailed()
        #expect(!p.allows(t) && !p.stale)
        p.unlocked(.hand, now: t)
        #expect(p.allows(t))
        p.passwordFailed()
        p.unlocked(.unclear, now: t)
        #expect(!p.allows(t) && p.stale)
        p.passwordChanged()
        #expect(p.allows(t) && !p.stale)
    }

    @Test("Waking the display looks for a face at once; after a manual lock any touch does, but not in the first second")
    func trigger() {
        var x = FaceTrigger(now: 0, count: 10, awake: false, fresh: false)
        #expect(x.tick(now: 5, count: 10, awake: false) == false)
        #expect(x.tick(now: 6, count: 10, awake: true) == true)
        #expect(x.tick(now: 6.25, count: 10, awake: true) == false)
        // Заперли сами: рука ещё движется — рано; никто не трогает — камера молчит сколько угодно.
        x = FaceTrigger(now: 0, count: 10, awake: true, fresh: false)
        #expect(x.tick(now: 0.25, count: 11, awake: true) == false)
        #expect(x.tick(now: 0.75, count: 12, awake: true) == false)
        #expect(x.tick(now: 60, count: 12, awake: true) == false)
        #expect(x.tick(now: 60.25, count: 13, awake: true) == true)
        // Мышь не останавливалась ни на миг — через секунду всё равно ищем.
        x = FaceTrigger(now: 0, count: 0, awake: true, fresh: false)
        let first = (1 ... 20).first { x.tick(now: Double($0) * 0.25, count: UInt64($0), awake: true) }
        #expect(first == 4)
        // Не нашли — следующий раз от движения через секунду.
        x.searched(now: 16)
        #expect(x.tick(now: 16.5, count: 32, awake: true) == false)
        #expect(x.tick(now: 17.25, count: 33, awake: true) == true)
        // Проснулся вместе с блокировкой.
        x = FaceTrigger(now: 0, count: 10, awake: true, fresh: true)
        #expect(x.tick(now: 0.25, count: 10, awake: true) == true)
    }

    @Test("Launched on the locked screen, the faces open only once the Mac is open; a failure is not repeated")
    func startAfterLaunch() {
        var c = FaceStart(needed: true)
        #expect(c.due(open: false) == false)
        #expect(c.due(open: true) == true)
        #expect(c.due(open: true) == false)
        // Экран заперся посреди открытия — попробуем ещё раз.
        c.failed(open: false)
        #expect(c.due(open: false) == false)
        #expect(c.due(open: true) == true)
        // Файл испорчен или человек отказался.
        c.failed(open: true)
        #expect(c.due(open: true) == false)
        var none = FaceStart(needed: false)
        #expect(none.due(open: true) == false)
    }

    @Test("Waiting for a blink, the dotted face turns to the person and blinks itself, without jumps")
    func blinkHint() {
        typealias Hint = FaceDots.Hint
        #expect(Hint.at(0, ended: nil) == .none)
        let shut = (0 ..< 450).map { Hint.at(Double($0) / 100, ended: nil).shut }
        // Глаза закрываются полностью и снова открываются — раз за разом.
        let blinks = zip(shut, shut.dropFirst()).filter { $0 <= 0.5 && $1 > 0.5 }.count
        #expect(blinks == 3 && shut.max()! > 0.99 && shut.min()! == 0)
        #expect(Hint.at(3, ended: nil).turn == 1)
        #expect(Hint.at(3, ended: 0.3) == Hint(turn: 0, shut: 0))
        // Рисунок меняется плавно: и при повороте к человеку, и при моргании, и когда ждать перестали.
        let d = FaceDots.shared
        func at(_ i: Int) -> [FaceDots.Dot] {
            let t = Double(i) / 60
            return d.frame(2 + t, answer: nil, ok: true, hint: .at(t, ended: t > 3 ? t - 3 : nil))
        }
        for i in 0 ..< 220 {
            for (a, b) in zip(at(i), at(i + 1)) { #expect(hypot(a.x - b.x, a.y - b.y) < 3) }
        }
    }

    @Test("Nothing is typed while the screen is not locked")
    func typingGuard() {
        // Экран на время теста открыт (на CI — тоже): ввод обязан отказаться.
        guard !FaceLock.isLocked else { return }
        #expect(throws: (any Error).self) { try FaceLock.type(Data("x".utf8), stop: FaceLock.Stop()) }
    }

    @Test("Dots stay inside the picture, gather into a check mark and move without jumps")
    func dots() {
        let d = FaceDots.shared
        func inside(_ f: [FaceDots.Dot]) -> Bool { f.allSatisfy { abs($0.x) < 52 && abs($0.y) < 52 && $0.radius > 0 && (0 ... 1).contains($0.opacity) } }
        #expect((0 ..< 200).allSatisfy { inside(d.frame(Double($0) * 0.05, answer: nil, ok: true)) })
        #expect((0 ... 40).allSatisfy { inside(d.frame(3, answer: Double($0) / 40, ok: true)) && inside(d.frame(3, answer: Double($0) / 40, ok: false)) })
        // Ответ начинается с того же кадра, на котором кончился поиск.
        for (a, b) in zip(d.frame(2, answer: nil, ok: true), d.frame(2, answer: 0, ok: true)) { #expect(hypot(a.x - b.x, a.y - b.y) < 0.01) }
        let end = d.frame(2, answer: 1, ok: true)
        #expect(end.allSatisfy { $0.tint == 1 && $0.opacity == 1 })
        // Галочка: правый конец выше левого, нижняя точка между ними.
        let left = end.min { $0.x < $1.x }!, right = end.max { $0.x < $1.x }!, low = end.max { $0.y < $1.y }!
        #expect(right.y < left.y && low.x > left.x && low.x < right.x)
        #expect(d.frame(1, answer: nil, ok: true, still: true).map(\.x) == d.frame(2, answer: nil, ok: true, still: true).map(\.x))
    }

    /// Связка ключей и Secure Enclave понарошку: на машине сборки их нет.
    private nonisolated final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var salts: [String: Data] = [:]
        private var keys: [Data: P256.KeyAgreement.PrivateKey] = [:]
        var count: Int { lock.withLock { salts.count } }

        var pepper: FacePepper {
            FacePepper(add: { id, d in self.lock.withLock { self.salts[id] = d } }, read: { id in self.lock.withLock { self.salts[id] } },
                       keep: { id in self.lock.withLock { self.salts = self.salts.filter { $0.key == id } } })
        }

        func make() -> FaceVault.Key {
            let k = P256.KeyAgreement.PrivateKey(), blob = Data(UUID().uuidString.utf8)
            lock.withLock { keys[blob] = k }
            return (blob, k.publicKey)
        }

        func open(_ v: FaceVault) throws -> FaceVault.Payload {
            let f = try v.read()
            return try v.unseal(f) { pub in
                guard let k = self.lock.withLock({ self.keys[f.key] }) else { throw FaceVault.Failure.unreadable }
                return try k.sharedSecretFromKeyAgreement(with: pub)
            }
        }
    }

    private func vault() -> (FaceVault, Fake) {
        let fake = Fake()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mmp-face-\(UUID().uuidString)/face.sealed")
        return (FaceVault(url: url, pepper: fake.pepper, makeKey: { fake.make() }), fake)
    }

    private func rewrite(_ v: FaceVault, _ f: [String: Any]) throws {
        try PropertyListSerialization.data(fromPropertyList: f, format: .binary, options: 0).write(to: v.url)
    }

    private func plist(_ v: FaceVault) throws -> [String: Any] {
        try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: v.url), format: nil) as? [String: Any])
    }

    private var full: FaceVault.Payload { .init(looks: [FaceLook(name: "Основной", prints: [print(0.7)])], attention: true, password: Data("пример-1".utf8)) }

    @Test("The file is private, opens only unchanged and hides the name and the password")
    func vaultFile() throws {
        let (v, fake) = vault(), full = full
        defer { try? FileManager.default.removeItem(at: v.url.deletingLastPathComponent()) }
        #expect(!v.exists && v.count == nil)
        try v.save(full)
        #expect(v.count == 1)
        #expect(try fake.open(v) == full)
        #expect(try FileManager.default.attributesOfItem(atPath: v.url.path)[.posixPermissions] as? Int == 0o600)
        let raw = try Data(contentsOf: v.url)
        #expect(raw.range(of: Data("пример-1".utf8)) == nil && raw.range(of: Data("Основной".utf8)) == nil)
        for (key, value) in [("looks", 5), ("attention", false), ("unlocks", false)] as [(String, Any)] {
            var f = try plist(v)
            let was = try Data(contentsOf: v.url)
            f[key] = value
            try rewrite(v, f)
            #expect(throws: (any Error).self) { try fake.open(v) }
            try was.write(to: v.url)
        }
        #expect(try fake.open(v) == full)
        try Data("мусор".utf8).write(to: v.url)
        #expect(v.exists && v.count == nil)
        try v.erase()
        #expect(!v.exists && fake.count == 0)
    }

    @Test("A key planted in the file is never used: the next save cannot be read with it")
    func plantedKey() throws {
        let (v, fake) = vault()
        defer { try? FileManager.default.removeItem(at: v.url.deletingLastPathComponent()) }
        try v.save(.init(looks: full.looks))
        let thief = fake.make(), own = try v.read().key
        var f = try plist(v)
        f["key"] = thief.blob
        f["publicKey"] = thief.publicKey.rawRepresentation
        try rewrite(v, f)
        try v.save(full)
        let saved = try v.read()
        #expect(saved.key != thief.blob && saved.key != own)
        #expect(try fake.open(v).password == full.password)
        #expect(try plist(v)["publicKey"] == nil)
    }

    @Test("An old copy of the file does not open after a new save or after erasing")
    func rollback() throws {
        let (v, fake) = vault()
        defer { try? FileManager.default.removeItem(at: v.url.deletingLastPathComponent()) }
        try v.save(full)
        let old = try Data(contentsOf: v.url)
        try v.save(.init(looks: full.looks, attention: true))
        #expect(fake.count == 1)
        try old.write(to: v.url)
        #expect(throws: (any Error).self) { try fake.open(v) }
        try v.save(full)
        let copy = try Data(contentsOf: v.url)
        try v.erase()
        try copy.write(to: v.url)
        #expect(throws: (any Error).self) { try fake.open(v) }
    }

    @Test("At launch the file opens by itself; the old kind still wants Touch ID")
    func opensSilently() throws {
        let (v, _) = vault()
        defer { try? FileManager.default.removeItem(at: v.url.deletingLastPathComponent()) }
        #expect(v.asksNothing)
        try v.save(full)
        #expect(try v.read().version == 3 && v.asksNothing)
        var f = try plist(v)
        f["version"] = 2
        try rewrite(v, f)
        #expect(!v.asksNothing)
    }

    @Test("The bundled model loads and gives a stable print of 128 numbers")
    func model() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Vendor/SFace/SFace.mlpackage").standardizedFileURL
        let compiled = try await MLModel.compileModel(at: root)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let engine = try FaceEngine(compiled: compiled)
        let box = CGRect(x: 0, y: 0, width: 112, height: 112)
        func picture(_ a: CIColor, _ b: CIColor) -> CIImage {
            CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 112, y: 112), "inputColor0": a, "inputColor1": b])!.outputImage!.cropped(to: box)
        }
        let one = try #require(try engine.embed(picture(.red, .white))), again = try #require(try engine.embed(picture(.red, .white)))
        let other = try #require(try engine.embed(picture(.blue, .black)))
        #expect(one.v.count == 128)
        #expect(one.similarity(again) > 0.999)
        // Красный и синий не перепутаны и не слились: порядок каналов доходит до модели.
        #expect(one.similarity(other) < 0.95)
    }
}
