import Core
import SwiftUI

/// Модуль «Face Unlock»: узнаёт хозяина по камере. Пока умеет записать лицо и проверить узнавание;
/// Mac сам не открывает.
public final class FaceUnlockModule: Module {
    static let id = "faceunlock"

    public let descriptor = ModuleDescriptor(
        id: FaceUnlockModule.id, name: "Face Unlock",
        summary: String(localized: "Узнаёт тебя по камере"),
        symbol: "person.fill.viewfinder", color: .face, permissions: [.camera], enabledByDefault: false)

    let store = FaceStore()

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        guard FaceVault.available else {
            return .limited(String(localized: "На этом Mac нет Secure Enclave, без него лицо не сохранить безопасно."))
        }
        return .running
    }

    public func deactivate() { store.lock() }

    public func settingsView() -> AnyView { AnyView(FaceSettings(store: store)) }

    /// Удаление приложения: лицо стираем сразу, а не через Корзину.
    public static func eraseData() { try? FaceVault.standard.erase() }
}
