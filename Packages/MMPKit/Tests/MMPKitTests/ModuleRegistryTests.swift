import SwiftUI
import Testing
@testable import Core

private final class SlowStubModule: Module {
    let descriptor: ModuleDescriptor
    var deactivateCalls = 0

    init(id: String) {
        self.descriptor = ModuleDescriptor(id: id, name: id, summary: "", symbol: "star", color: .system, enabledByDefault: false)
    }

    func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        try? await Task.sleep(for: .milliseconds(80))
        return .running
    }

    func deactivate() {
        deactivateCalls += 1
    }

    func settingsView() -> AnyView { AnyView(EmptyView()) }
}

@Suite("ModuleRegistry")
struct ModuleRegistryTests {
    @Test("Russian plural helper handles edge numbers")
    func russianPlurals() {
        let p = { (n: Int) in ModuleRegistry.plural(n, "модуль", "модуля", "модулей") }
        #expect(p(1) == "модуль")
        #expect(p(2) == "модуля")
        #expect(p(4) == "модуля")
        #expect(p(5) == "модулей")
        #expect(p(11) == "модулей")
        #expect(p(12) == "модулей")
        #expect(p(21) == "модуль")
        #expect(p(23) == "модуля")
        #expect(p(111) == "модулей")
    }

    @Test("Rapid enable then disable never leaves an async module running")
    func rapidToggleRace() async {
        let id = "test.race.\(UUID().uuidString)"
        let stub = SlowStubModule(id: id)
        let registry = ModuleRegistry(modules: [stub])
        defer { UserDefaults.standard.removeObject(forKey: "module.\(id).enabled") }

        registry.setEnabled(id, true)
        try? await Task.sleep(for: .milliseconds(15))
        registry.setEnabled(id, false)
        try? await Task.sleep(for: .milliseconds(120))

        #expect(!registry.isEnabled(id))
        #expect(registry.status(id) == .off)
        #expect(stub.deactivateCalls >= 1)
    }
}
