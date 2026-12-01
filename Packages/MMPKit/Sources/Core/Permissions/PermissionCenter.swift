import AppKit
import ApplicationServices
import CoreGraphics

/// Разрешения, которые нужны модулям.
public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case accessibility, screenRecording, fullDiskAccess, clipboard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .accessibility: String(localized: "Универсальный доступ")
        case .screenRecording: String(localized: "Запись экрана")
        case .fullDiskAccess: String(localized: "Полный доступ к диску")
        case .clipboard: String(localized: "Доступ к буферу обмена")
        }
    }

    /// Что разрешение даёт, простыми словами.
    public var purpose: String {
        switch self {
        case .accessibility: String(localized: "Перехват клавиш, управление окнами, понимание, где фокус")
        case .screenRecording: String(localized: "Снимки экрана и окон, распознавание текста")
        case .fullDiskAccess: String(localized: "Поиск кешей и остатков приложений при очистке")
        case .clipboard: String(localized: "История буфера без системных предупреждений")
        }
    }

    var settingsURL: URL {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .fullDiskAccess: "Privacy_AllFiles"
        case .clipboard: "Privacy_Pasteboard"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionState: Equatable, Sendable {
    case granted, denied, unknown
}

/// Центр разрешений: проверяет состояние на лету и сообщает об изменениях.
@Observable public final class PermissionCenter {
    public static let shared = PermissionCenter()

    public private(set) var states: [Permission: PermissionState] = [:]
    /// Вызывается при любом изменении состояния разрешения.
    @ObservationIgnored public var onChange: ((Permission, PermissionState) -> Void)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    private let log = Log.logger("Permissions")

    private init() {
        for p in Permission.allCases { states[p] = Self.check(p) }
    }

    public func state(_ p: Permission) -> PermissionState { states[p] ?? .unknown }
    public func isGranted(_ p: Permission) -> Bool { state(p) == .granted }

    /// Перепроверка раз в 2 с: отзыв разрешения в Системных настройках не присылает уведомлений.
    public func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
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
        }
    }
}
