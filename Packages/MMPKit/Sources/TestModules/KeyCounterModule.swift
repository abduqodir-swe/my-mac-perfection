import Core
import CoreGraphics
import SwiftUI

/// Тестовый модуль фазы 1: считает нажатия клавиш через InputHub.
/// Проверяет тумблер, разрешение «Универсальный доступ» на лету и аварийную комбинацию.
/// Что нажато, не запоминает — только число.
public final class KeyCounterModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "test.keys", name: "Тест: счётчик клавиш",
        summary: "Считает нажатия через общий перехватчик",
        symbol: "keyboard", color: .input, permissions: [.accessibility])

    let model = Model()
    private var token: InputHandlerToken?
    private var hub: InputHub?

    @Observable final class Model {
        nonisolated deinit {}
        var count = 0
    }

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        hub = context.input
        let model = self.model
        token = context.input.register(owner: descriptor.id, priority: 0, events: [.keyDown]) { _, _ in
            // Побочная работа — после решения, не внутри обработчика.
            DispatchQueue.main.async { model.count += 1 }
            return .pass
        }
        switch context.input.state {
        case .running: return .running
        case .noPermission: return .limited("Перехватчик ждёт «Универсального доступа»")
        case .suspended: return .limited("Перехват отключён аварийной комбинацией")
        default: return .limited("Перехватчик не создан")
        }
    }

    public func deactivate() {
        if let token { hub?.unregister(token) }
        token = nil
    }

    public func settingsView() -> AnyView {
        AnyView(KeyCounterSettings(model: model))
    }
}

struct KeyCounterSettings: View {
    let model: KeyCounterModule.Model
    var body: some View {
        Card {
            Row("Нажатий с запуска модуля", subtitle: "Сами клавиши не записываются") {
                EmptyView()
            } trailing: {
                Text("\(model.count)").font(Typo.numeric).foregroundStyle(Palette.textPrimary)
            }
            Row("Аварийная комбинация", subtitle: "Разом отключает все перехваты") {
                EmptyView()
            } trailing: {
                KeyHint(InputHub.panicTitle)
            }
        }
    }
}
