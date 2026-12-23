import Foundation
import Testing
@testable import Input

@Suite("KnockModule") @MainActor
struct KnockModuleTests {
    private func defaults(_ values: [String: Any]) -> UserDefaults {
        let name = "mmp.tests.knock.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for (k, v) in values { d.set(v, forKey: k) }
        return d
    }

    @Test("Old toggle inside Input moves to the module toggle, other settings stay")
    func migratesOldToggle() {
        let d = defaults(["module.input.knock.enabled": true, "module.input.knock.level": "light"])
        KnockModule.migrate(d)
        #expect(d.object(forKey: "module.knock.enabled") as? Bool == true)
        #expect(d.object(forKey: "module.input.knock.enabled") == nil)
        #expect(d.string(forKey: "module.input.knock.level") == "light")
    }

    @Test("Knocks stay off if the Input module was off, and an existing module toggle wins")
    func respectsInputAndNewToggle() {
        let off = defaults(["module.input.knock.enabled": true, "module.input.enabled": false])
        KnockModule.migrate(off)
        #expect(off.object(forKey: "module.knock.enabled") as? Bool == false)
        let kept = defaults(["module.input.knock.enabled": true, "module.knock.enabled": false])
        KnockModule.migrate(kept)
        #expect(kept.object(forKey: "module.knock.enabled") as? Bool == false)
    }

    @Test("Fresh install writes nothing")
    func freshInstall() {
        let d = defaults([:])
        KnockModule.migrate(d)
        #expect(d.object(forKey: "module.knock.enabled") == nil)
    }
}
