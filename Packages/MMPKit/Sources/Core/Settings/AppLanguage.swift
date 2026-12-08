import AppKit

/// Язык интерфейса. Строки лежат в одном каталоге в бандле приложения (`App/Resources/Localizable.xcstrings`),
/// ключ — русский текст. Выбор хранится как `AppleLanguages` в настройках приложения: система читает его
/// при запуске, поэтому после смены приложение перезапускается.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system, ru, en

    static let key = "AppleLanguages"

    /// Выбранный в настройках язык (`.system`, если выбор не делали).
    public static var selected: AppLanguage {
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        guard let list = domain[key] as? [String], let first = list.first else { return .system }
        if first.hasPrefix("en") { return .en }
        if first.hasPrefix("ru") { return .ru }
        return .system
    }

    /// Сменить язык и перезапустить приложение.
    public static func select(_ language: AppLanguage) {
        guard language != selected else { return }
        switch language {
        case .system: UserDefaults.standard.removeObject(forKey: key)
        case .ru, .en: UserDefaults.standard.set([language.rawValue], forKey: key)
        }
        UserDefaults.standard.synchronize()
        LaunchGuard.relaunch()
    }

    /// «Как в системе» при системе без русского и английского: язык разработки русский, и система показала бы
    /// русский — берём английский. Только на этот запуск (домен аргументов), выбор в настройках не трогаем.
    /// Звать первым делом в main, до любой локализованной строки.
    public static func applySystemFallback() {
        guard selected == .system else { return }
        let system = Locale.preferredLanguages
        guard !system.contains(where: { $0.hasPrefix("ru") || $0.hasPrefix("en") }) else { return }
        let d = UserDefaults.standard
        var args = d.volatileDomain(forName: UserDefaults.argumentDomain)
        args[key] = ["en"]
        d.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }

    /// Язык, на котором сейчас показан интерфейс.
    nonisolated public static var current: AppLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? .en : .ru
    }

    /// Название в списке выбора — всегда на своём языке, кроме «Как в системе».
    public var title: String {
        switch self {
        case .system: String(localized: "Как в системе")
        case .ru: "Русский"
        case .en: "English"
        }
    }
}

/// Локаль для дат, дней недели и чисел — по языку интерфейса, регион из системы.
nonisolated public enum AppLocale {
    /// Регион (en_UZ, а не просто en) и системные переопределения (24 часа, календарь) сохраняются: от языка
    /// интерфейса зависят только названия, а не 12/24 часа и единицы измерения.
    public static var current: Locale {
        let system = Locale.current
        var c = Locale.Components(locale: system)
        c.languageComponents = Locale.Language.Components(languageCode: Locale.LanguageCode(AppLanguage.current.rawValue),
                                                          script: nil, region: system.region)
        return Locale(components: c)
    }
}
