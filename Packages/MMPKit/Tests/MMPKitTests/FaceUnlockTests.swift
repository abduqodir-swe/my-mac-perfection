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

    @Test("Enrollment works whichever side comes first and from a low camera", arguments: [1.0, -1.0], [0.0, 15.0])
    func enrollment(sign: Double, low: Double) {
        var e = FaceEnrollment()
        var t = 0.0
        func feed(_ yaw: Double, _ pitch: Double) { for _ in 0 ..< FaceEnrollment.perStep { t += 0.2; #expect(e.add(frame(yaw: yaw, pitch: low + pitch), at: t) == .ok) } }
        feed(2, 0)
        #expect(e.step == .side)
        feed(20 * sign, 0)
        #expect(e.step == .otherSide)
        #expect(e.add(frame(yaw: 20 * sign, pitch: low), at: t + 1) == .otherWay)
        feed(-20 * sign, 0)
        #expect(e.step == .tilt)
        feed(0, -10)
        #expect(e.done && e.progress == 1)
        #expect(e.prints.count == FaceEnrollment.perStep * 4)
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
