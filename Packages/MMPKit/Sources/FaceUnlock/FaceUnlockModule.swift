import Core
import SwiftUI

/// Модуль «Face Unlock»: узнаёт хозяина по камере и открывает Mac с экрана блокировки.
public final class FaceUnlockModule: Module {
    nonisolated deinit {}
    static let id = "faceunlock"

    public let descriptor = ModuleDescriptor(
        id: FaceUnlockModule.id, name: "Face Unlock",
        summary: "",
        symbol: "person.fill.viewfinder", color: .face, permissions: [.camera], enabledByDefault: false)

    let store = FaceStore()
    let island = FaceIsland()
    private var unlocker: FaceUnlocker?
    private var start = FaceStart(needed: false)

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        guard FaceVault.available else {
            return .limited(String(localized: "На этом Mac нет Secure Enclave, без него лицо не сохранить безопасно."))
        }
        let u = FaceUnlocker(store: store, island: island, log: context.log)
        unlocker = u
        start = FaceStart(needed: store.hasFace)
        u.onOpen = { [weak self] in self?.openStore() }
        openStore()
        return .running
    }

    private func openStore() {
        guard unlocker != nil, start.due(open: FaceLock.screen == .open) else { return }
        Task {
            if await !store.unlock(String(localized: "включить Face Unlock")) { start.failed(open: FaceLock.screen == .open) }
        }
    }

    public func deactivate() {
        FaceScan.current?.cancel()
        unlocker?.close()
        unlocker = nil
        store.lock()
        island.close()
    }

    public func settingsView() -> AnyView { AnyView(FaceSettings(store: store, island: island) { [weak self] in self?.unlocker?.passwordChanged() }) }

    #if DEBUG
    /// Самопроверка: face ok | no | blink | scan | hide — только показать анимацию, ничего не открывает.
    public func debug(_ arg: String) {
        switch arg {
        case "ok", "no": island.demo(arg == "ok")
        case "blink": island.demoBlink()
        case "scan": island.scan()
        case "hide": island.hide()
        default: break
        }
    }
    #endif

    /// Удаление приложения: лицо стираем сразу, а не через Корзину.
    public static func eraseData() { try? FaceVault.standard.erase() }
}
