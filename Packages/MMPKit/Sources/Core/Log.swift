import Foundation
import os

/// Логи: `os.Logger` с подсистемой приложения и категорией на модуль.
/// Смотреть: Console.app, фильтр по подсистеме, или `log stream --predicate 'subsystem BEGINSWITH "local.mymacperfection"'`.
public enum Log {
    public nonisolated static let subsystem = Bundle.main.bundleIdentifier ?? "local.mymacperfection.app"

    public nonisolated static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }

    /// Signposts на точках входа — замеры в Instruments.
    public nonisolated static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    nonisolated static let core = logger("Core")
}
