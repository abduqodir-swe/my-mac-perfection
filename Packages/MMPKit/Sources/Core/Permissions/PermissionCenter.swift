import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

/// Разрешения, которые нужны модулям.
public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case accessibility, screenRecording, fullDiskAccess, clipboard, camera

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .accessibility: String(localized: "Универсальный доступ")
        case .screenRecording: String(localized: "Запись экрана")
        case .fullDiskAccess: String(localized: "Полный доступ к диску")
        case .clipboard: String(localized: "Доступ к буферу обмена")
        case .camera: String(localized: "Камера")
        }
    }

    /// Что разрешение даёт, простыми словами.
    public var purpose: String {
        switch self {
        case .accessibility: String(localized: "Перехват клавиш, управление окнами, понимание, где фокус")
        case .screenRecording: String(localized: "Снимки экрана и окон, распознавание текста")
        case .fullDiskAccess: String(localized: "Поиск кешей и остатков приложений при очистке")
        case .clipboard: String(localized: "История буфера без системных предупреждений")
        case .camera: String(localized: "Узнавание лица в Face Unlock")
        }
    }

    var settingsURL: URL {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .fullDiskAccess: "Privacy_AllFiles"
        case .clipboard: "Privacy_Pasteboard"
        case .camera: "Privacy_Camera"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionState: Equatable, Sendable {
    case granted, denied, unknown
}

/// Центр разрешений: проверяет состояние на лету и сообщает об изменениях.
@Observable public final class PermissionCenter {
    nonisolated deinit {}
    public static let shared = PermissionCenter()

    public private(set) var states: [Permission: PermissionState] = [:]
    /// Вызывается при любом изменении состояния разрешения.
    @ObservationIgnored public var onChange: ((Permission, PermissionState) -> Void)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    /// Открыто ли окно, где пользователь следит за разрешениями (настройки, знакомство): тогда опрос частый.
    @ObservationIgnored public var isWatched: () -> Bool = { false }
    private let log = Log.logger("Permissions")

    private init() {
        for p in Permission.allCases { states[p] = Self.check(p) }
    }

    public func state(_ p: Permission) -> PermissionState { states[p] ?? .unknown }
    public func isGranted(_ p: Permission) -> Bool { state(p) == .granted }

    /// Перепроверка: отзыв разрешения в Системных настройках не присылает уведомлений. Часто (раз в 2 с) — пока
    /// модуль ждёт разрешения или открыто окно настроек/знакомства, иначе раз в 30 с и при выходе приложения вперёд.
    public func start() {
        observeActivation()
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                refresh()
                try? await Task.sleep(for: .seconds(needsFastPoll ? Self.fastInterval : Self.slowInterval))
            }
        }
    }

    /// Проверить сейчас и пересчитать частоту опроса: приложение вышло вперёд, окно открылось, модуль ждёт разрешения.
    public func wake() {
        guard pollTask != nil else { return }
        pollTask?.cancel()
        pollTask = nil
        start()
    }

    private static let fastInterval = 2.0
    private static let slowInterval = 30.0

    /// Нужен частый опрос: открыто окно, где видны разрешения, или у включённого модуля нет разрешения.
    private var needsFastPoll: Bool {
        if isWatched() { return true }
        guard let registry = ModuleRegistry.shared else { return false }
        return registry.modules.contains { m in
            registry.isEnabled(m.descriptor.id) && m.descriptor.permissions.contains { !isGranted($0) }
        }
    }

    private func observeActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
    }

    public func refresh() {
        for p in Permission.allCases {
            let new = Self.check(p)
            if states[p] != new {
                let old = states[p]
                states[p] = new
                log.info("Разрешение \(p.rawValue, privacy: .public): \(old.map { "\($0)" } ?? "?", privacy: .public) → \("\(new)", privacy: .public)")
                onChange?(p, new)
            }
        }
    }

    /// Запросить: системный диалог, где он есть, и Системные настройки на нужной странице.
    public func request(_ p: Permission) {
        switch p {
        case .accessibility:
            // Значение kAXTrustedCheckOptionPrompt: сама константа в Swift 6 — изменяемое глобальное состояние.
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts) { NSWorkspace.shared.open(p.settingsURL) }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(p.settingsURL) }
        case .fullDiskAccess, .clipboard:
            NSWorkspace.shared.open(p.settingsURL)
        case .camera:
            // Системный вопрос бывает один раз; после отказа — только настройки.
            guard AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else {
                NSWorkspace.shared.open(p.settingsURL)
                return
            }
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                refresh()
            }
        }
    }

    static func check(_ p: Permission) -> PermissionState {
        switch p {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .fullDiskAccess:
            // Системная база TCC читается только с полным доступом к диску.
            let probe = "/Library/Application Support/com.apple.TCC/TCC.db"
            if let h = FileHandle(forReadingAtPath: probe) { try? h.close(); return .granted }
            return .denied
        case .clipboard:
            // На 27.3 новое приложение сразу получает .alwaysAllow (проверка 2 фазы 0).
            // До 15.4 запроса доступа к буферу нет вовсе — доступ открыт.
            guard #available(macOS 15.4, *) else { return .granted }
            switch NSPasteboard.general.accessBehavior {
            case .alwaysAllow, .default: return .granted
            case .alwaysDeny: return .denied
            case .ask: return .unknown
            @unknown default: return .unknown
            }
        case .camera:
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: return .granted
            case .notDetermined: return .unknown
            default: return .denied
            }
        }
    }
}
