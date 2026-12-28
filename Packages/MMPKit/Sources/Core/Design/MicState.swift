import Foundation
import Observation

/// Микрофон выключен тумблером «Система → Микрофон». Модуль «Система» ставит флаг,
/// остров и маскоты показывают состояние (модули друг о друге не знают — только о Core).
@Observable public final class MicState {
    nonisolated deinit {}
    public static let shared = MicState()
    public var muted = false
    /// Время последнего переключения — по нему остров показывает короткое подтверждение.
    public var changedAt: Date?
    /// Переключение микрофона: регистрирует модуль «Система», вызывает остров.
    @ObservationIgnored public var toggle: (() -> Void)?
    private init() {}
}
