import AppKit
import Combine
import Core
import Sparkle

/// Обновления по воздуху (Sparkle). Лента — appcast.xml в публичном репозитории (SUFeedURL в Info.plist),
/// каждое обновление подписано ключом автора (SUPublicEDKey). В dev-копии выключено: её обновлять нечем.
@Observable
final class AppUpdater: NSObject {
    nonisolated deinit {}
    static let shared = AppUpdater()

    /// Стабильная сборка: только у неё есть лента обновлений.
    let isAvailable = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == false
    private(set) var canCheck = false
    /// Версия, найденная фоновой проверкой — показывается плашкой в главном меню.
    private(set) var availableVersion: String?
    private var controller: SPUStandardUpdaterController?
    private var watch: AnyCancellable?

    func start() {
        guard isAvailable, controller == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        controller = c
        watch = c.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] v in self?.canCheck = v }
    }

    /// Проверять раз в день сама.
    var automatic: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Проверить сейчас (кнопка в настройках).
    func check() {
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    // Приложение живёт в строке меню без Dock: окно обновления показываем мягко, без кражи фокуса.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard handleShowingUpdate, !state.userInitiated else { return }
        availableVersion = update.displayVersionString
        Toasts.shared.show(String(localized: "Доступна версия \(update.displayVersionString)"), symbol: "arrow.down.circle.fill", tint: Palette.accent)
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
