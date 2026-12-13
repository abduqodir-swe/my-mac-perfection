import Foundation
import Testing
@testable import Core

@Suite("SettingsTransfer")
struct SettingsTransferTests {
    @Test("Exportable key filter excludes system, internal, and volatile Sparkle keys")
    func exportableKeys() {
        #expect(SettingsTransfer.isExportable("module.notch.enabled"))
        #expect(SettingsTransfer.isExportable("app.theme"))
        #expect(SettingsTransfer.isExportable("SUEnableAutomaticChecks"))
        #expect(SettingsTransfer.isExportable("SUScheduledCheckInterval"))

        #expect(!SettingsTransfer.isExportable("internal.onboardingDone"))
        #expect(!SettingsTransfer.isExportable("internal.lastBackup"))
        #expect(!SettingsTransfer.isExportable("SULastCheckTime"))
        #expect(!SettingsTransfer.isExportable("NSWindow Frame Settings"))
        #expect(!SettingsTransfer.isExportable("AppleLanguages"))
        #expect(!SettingsTransfer.isExportable("com.apple.trackpad.scaling"))
    }

    @Test("Typed Value preserves Bool, Int, Double, String, Date, Data, Array, and Dict")
    func valueRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let original: [String: SettingsTransfer.Value] = [
            "b": .bool(true),
            "i": .int(42),
            "d": .double(3.5),
            "s": .string("hello"),
            "t": .date(now),
            "raw": .data(Data([0xDE, 0xAD, 0xBE, 0xEF])),
            "arr": .array([.int(1), .string("two"), .bool(false)]),
            "dict": .dict(["nested": .double(1.25)]),
        ]
        let encoded = try SettingsTransfer.encoder().encode(original)
        let decoded = try SettingsTransfer.decoder().decode([String: SettingsTransfer.Value].self, from: encoded)
        #expect(decoded == original)
    }

    @Test("Value.init distinguishes Bool from Int and Double from NSNumber")
    func valueFromAny() {
        #expect(SettingsTransfer.Value(true) == .bool(true))
        #expect(SettingsTransfer.Value(false) == .bool(false))
        #expect(SettingsTransfer.Value(1) == .int(1))
        #expect(SettingsTransfer.Value(0) == .int(0))
        #expect(SettingsTransfer.Value(2.5) == .double(2.5))
    }

    @Test("Import rejects files from newer schema format")
    func importRejectsNewerFormat() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mmp-future-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let json = """
        {"format": 999, "app": "My Mac Perfection", "version": "9.0", "exportedAt": "2026-12-12T00:00:00Z", "settings": {}}
        """
        try Data(json.utf8).write(to: tmp)
        #expect(throws: Error.self) {
            try SettingsTransfer.shared.importSettings(from: tmp)
        }
    }
}
