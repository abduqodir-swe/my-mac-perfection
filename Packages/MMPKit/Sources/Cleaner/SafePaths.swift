import Foundation

/// Куда очистке можно: только внутрь разрешённых каталогов, по ссылкам не выходит.
/// Проверка — перед каждым перемещением в Корзину, а не только при поиске: между ними файлы могли измениться.
nonisolated enum SafePaths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()

    /// Разрешённые корни (относительно дома). Сам корень удалить нельзя — только то, что внутри.
    static let roots: [String] = [
        "Library/Caches",
        "Library/Logs",
        "Library/Developer/Xcode/DerivedData",
        "Library/Developer/Xcode/Archives",
        "Library/Developer/Xcode/iOS DeviceSupport",
        "Library/Developer/Xcode/watchOS DeviceSupport",
        "Library/Developer/Xcode/tvOS DeviceSupport",
        "Library/Developer/Xcode/visionOS DeviceSupport",
        "Library/Developer/Xcode/UserData/Previews",
        "Library/Developer/CoreSimulator/Caches",
        "Library/pnpm/store",
        ".npm/_cacache",
        ".npm/_npx",
        ".npm/_logs",
        ".pnpm-store",
        ".yarn/berry/cache",
        ".cache/uv",
        ".cache/go-build",
        ".cargo/registry/cache",
        ".cargo/registry/src",
        ".cargo/git",
        ".gradle/caches",
        ".bun/install/cache",
        "go/pkg/mod/cache/download",
    ]

    /// Разрешённые корни как полные пути (ссылки в самих корнях раскрыты).
    static let resolvedRoots: [String] = roots.map { home.appendingPathComponent($0).resolvingSymlinksInPath().path }

    /// Наши собственные данные не трогаем никогда.
    static let ownBundles: Set<String> = ["com.mymacperfection.app", "local.mymacperfection.app", "local.mymacperfection.app.dev"]

    /// Части имён, которые не трогаем никогда: учётные записи, связка ключей, пароли, Экранное время,
    /// корпоративная защита (их проверки целостности срабатывают на удаление), скачанные модели.
    static let denyFragments = ["account", "icloud", "appleid", "authkit", "authentication", "authorization", "keychain",
                                "passkit", "screentime", "inputmethod", "1password", "bitwarden", "lastpass", "dashlane",
                                "keeper", "crowdstrike", "sentinelone", "jamf", "kandji", "mosyle", "huggingface"]

    static func denied(_ path: String) -> Bool {
        let low = path.lowercased()
        return denyFragments.contains { low.contains($0) }
    }

    /// Путь для журнала и интерфейса: от «~», без имени пользователя.
    static func short(_ path: String) -> String {
        path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }

    static func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? home.path + path.dropFirst(1) : path
    }

    enum Refusal: Error, CustomStringConvertible {
        case outside(String), missing(String), root(String)
        var description: String {
            switch self {
            case let .outside(p): String(localized: "Вне разрешённых папок: \(p)")
            case let .missing(p): String(localized: "Уже нет: \(p)")
            case let .root(p): String(localized: "Это сама разрешённая папка: \(p)")
            }
        }
    }

    /// Проверить путь перед удалением. Ссылки раскрываются только у родителя — сам элемент, если он ссылка,
    /// уходит как ссылка (то, на что она указывает, не трогается). Возвращает путь, который можно перемещать.
    static func check(_ url: URL) throws -> URL {
        // «..» и «.» внутри пути — сразу отказ: после ссылки «..» ведёт совсем не туда, куда читается.
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(where: { $0 == ".." || $0 == "." }) else {
            throw Refusal.outside(url.path)
        }
        let std = url.standardizedFileURL
        let name = std.lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw Refusal.outside(std.path) }
        let parent = std.deletingLastPathComponent().resolvingSymlinksInPath()
        let real = parent.appendingPathComponent(name)
        var st = stat()
        guard lstat(real.path, &st) == 0 else { throw Refusal.missing(real.path) }
        let p = real.path
        if resolvedRoots.contains(p) { throw Refusal.root(p) }
        guard resolvedRoots.contains(where: { p.hasPrefix($0 + "/") }) else { throw Refusal.outside(p) }
        if ownBundles.contains(where: { p.contains("/\($0)") }) || denied(String(p.dropFirst(home.path.count))) { throw Refusal.outside(p) }
        return real
    }

    static func allowed(_ url: URL) -> Bool { (try? check(url)) != nil }

    /// Файлы пользователя: только внутри папок поиска больших файлов, не скрытое, не внутри медиатек.
    static func checkUserFile(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(where: { $0 == ".." || $0 == "." }) else {
            throw Refusal.outside(url.path)
        }
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let real = parent.appendingPathComponent(name)
        var st = stat()
        guard lstat(real.path, &st) == 0 else { throw Refusal.missing(real.path) }
        let roots = FileScan.roots.map { home.appendingPathComponent($0).resolvingSymlinksInPath().path }
        let p = real.path
        if roots.contains(p) { throw Refusal.root(p) }
        guard let root = roots.first(where: { p.hasPrefix($0 + "/") }) else { throw Refusal.outside(p) }
        let inside = p.dropFirst(root.count + 1).split(separator: "/")
        if inside.contains(where: { $0.hasPrefix(".") || FileScan.libraryExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            throw Refusal.outside(p)
        }
        return real
    }
}
