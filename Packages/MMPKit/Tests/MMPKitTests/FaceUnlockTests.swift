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

    @Test("The sealed file opens only with its own key and only unchanged")
    func vault() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let p = FaceVault.Payload(looks: [FaceLook(name: "Основной", prints: [print(0.7)])])
        let f = try FaceVault.seal(p, key: Data(), publicKey: key.publicKey)
        #expect(try FaceVault.unseal(f) { try key.sharedSecretFromKeyAgreement(with: $0) } == p)
        #expect(!f.box.contains(Data("Основной".utf8)))
        #expect(throws: (any Error).self) { try FaceVault.unseal(f) { try P256.KeyAgreement.PrivateKey().sharedSecretFromKeyAgreement(with: $0) } }
        let forged = FaceVault.File(key: f.key, publicKey: f.publicKey, ephemeral: f.ephemeral, looks: 5, box: f.box)
        #expect(throws: (any Error).self) { try FaceVault.unseal(forged) { try key.sharedSecretFromKeyAgreement(with: $0) } }
    }

    @Test("The file is private, saving keeps the key, erasing leaves nothing")
    func vaultFile() throws {
        let v = FaceVault(url: FileManager.default.temporaryDirectory.appendingPathComponent("mmp-face-\(UUID().uuidString)/face.sealed"))
        defer { try? FileManager.default.removeItem(at: v.url.deletingLastPathComponent()) }
        #expect(!v.exists && v.count == nil)
        let key = P256.KeyAgreement.PrivateKey()
        try v.write(.init(), key: Data([1, 2]), publicKey: key.publicKey)
        #expect(v.count == 0)
        try v.save(.init(looks: [FaceLook(name: "a", prints: [print(1)])]))
        #expect(v.count == 1)
        #expect(try v.read().key == Data([1, 2]))
        #expect(try FileManager.default.attributesOfItem(atPath: v.url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FaceVault.unseal(v.read()) { try key.sharedSecretFromKeyAgreement(with: $0) }.looks.count == 1)
        try Data("мусор".utf8).write(to: v.url)
        #expect(v.exists && v.count == nil)
        try v.erase()
        #expect(!v.exists)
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
