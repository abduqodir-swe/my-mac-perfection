import AppKit
import Carbon
import Core
import os

/// «Раскладка для каждого приложения»: какую раскладку выбрал в приложении — та и включается,
/// когда к нему возвращаешься (в Telegram — русская, в Xcode и Терминале — английская).
@Observable final class AppLayouts {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("appLayout.enabled")
    static let mapKey = ModuleDefaults(moduleID: "macfixes").key("appLayout.map")

    /// Приложение → id раскладки.
    private(set) var map: [String: String] = UserDefaults.standard.dictionary(forKey: AppLayouts.mapKey) as? [String: String] ?? [:]

    @ObservationIgnored private var log = Log.logger("macfixes")
    @ObservationIgnored private var appObserver: NSObjectProtocol?
    @ObservationIgnored private var sourceObserver: NSObjectProtocol?
    /// Только что сами включили раскладку при смене приложения — это не выбор пользователя.
    @ObservationIgnored private var switching = false

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard appObserver == nil else { return }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app?.bundleIdentifier) }
        }
        sourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sourceChanged() }
        }
    }

    func stop() {
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = sourceObserver { DistributedNotificationCenter.default().removeObserver(o) }
        appObserver = nil
        sourceObserver = nil
    }

    private func activated(_ bundle: String?) {
        guard isEnabled, let bundle, bundle != Bundle.main.bundleIdentifier else { return }
        guard let want = map[bundle], let cur = KeyLayout.current, cur.id != want,
              let layout = KeyLayout.enabled.first(where: { $0.id == want }) else { return }
        switching = true
        layout.select()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.switching = false }
        log.info("Раскладка приложения: \(bundle, privacy: .public) → \(layout.name, privacy: .public)")
    }

    /// Раскладку сменили — запоминаем её за приложением впереди.
    private func sourceChanged() {
        guard isEnabled, !switching, let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, let cur = KeyLayout.current else { return }
        // Методы ввода (эмодзи, диктовка) не запоминаем — только раскладки.
        guard KeyLayout.enabled.contains(where: { $0.id == cur.id }), map[bundle] != cur.id else { return }
        map[bundle] = cur.id
        save()
    }

    func set(_ bundle: String, layout id: String?) {
        map[bundle] = id
        save()
    }

    private func save() { UserDefaults.standard.set(map, forKey: Self.mapKey) }
}
