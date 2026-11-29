import AppKit
import Core
import SwiftUI
import os

/// Раздел Mac Fixes «“Музыка” по клавише Play»: если медиа-клавиша запустила «Музыку», закрываем её.
/// macOS сама открывает «Музыку», когда ничего не играет и нажата Play. Запуск, который клавиша не объясняет
/// (открыл сам, Siri, автоматизация), не трогаем.
final class MusicBlock {
    private static let musicIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]
    /// Сколько секунд после медиа-клавиши запуск «Музыки» считаем вызванным клавишей.
    private static let window: Double = 3
    private static let mediaKeys: Set<Int> = [16, 17, 18, 19, 20]   // play, next, previous, fast, rewind

    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")
    private var lastMediaKey: Date?
    private var observer: NSObjectProtocol?
    private(set) var blockedCount = 0

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("music.enabled")
    var isEnabled: Bool { defaults.value("music.enabled") as? Bool ?? true }

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.launched(app) }
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        lastMediaKey = nil
    }

    /// Медиа-клавиши приходят как NX_SYSDEFINED (тип 14), подтип 8. Только запоминаем время, событие пропускаем.
    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return .pass }
        let key = (ns.data1 & 0xFFFF0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
        if down, Self.mediaKeys.contains(key) { lastMediaKey = Date() }
        return .pass
    }

    private func launched(_ app: NSRunningApplication?) {
        guard isEnabled, let app, Self.musicIDs.contains(app.bundleIdentifier ?? ""),
              let pressed = lastMediaKey, Date().timeIntervalSince(pressed) < Self.window else { return }
        lastMediaKey = nil
        app.forceTerminate()
        blockedCount += 1
        log.info("«Музыка» запущена медиа-клавишей — закрыта")
        Toasts.shared.show(String(localized: "«Музыка» не открылась: её запустила клавиша Play"), symbol: "music.note", tint: ModuleColor.finder.color)
    }
}

struct MusicBlockSection: View {
    var body: some View {
        Card {
            Row(String(localized: "Как работает"), subtitle: String(localized: "Когда ничего не играет, macOS открывает «Музыку» по клавише Play. Модуль сразу её закрывает. Если открыть «Музыку» самому, она работает как обычно.")) {
                Image(systemName: "playpause.fill").foregroundStyle(Palette.textSecondary).frame(width: 22)
            }
        }
    }
}
