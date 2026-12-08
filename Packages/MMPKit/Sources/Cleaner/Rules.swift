import CoreServices
import Foundation

/// Что искать. Каждое правило знает свой инструмент: где его мусор и почему его можно удалить.
/// Размеры здесь не считаются — это делает поиск, параллельно.
nonisolated enum Rules {
    /// Правило dev-инструмента: папка (относительно дома), что удаляется — она целиком или её содержимое.
    struct Dev {
        let path: String
        let title: String
        let reason: String
        let safety: Safety
        /// Чьё это: приложение надо закрыть перед очисткой.
        let bundleID: String?
        /// true — в Корзину уходит содержимое (сама папка остаётся), false — папка целиком.
        /// У папок, которые сами — разрешённый корень, всегда true: корень удалять нельзя.
        let contents: Bool
    }

    static let dev: [Dev] = [
        Dev(path: "Library/Developer/Xcode/DerivedData", title: String(localized: "Xcode: промежуточные файлы сборки"),
            reason: String(localized: "Xcode пересоберёт их при следующей сборке"), safety: .safe, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: "Library/Developer/Xcode/UserData/Previews", title: String(localized: "Xcode: превью SwiftUI"),
            reason: String(localized: "Создаются заново при открытии превью"), safety: .safe, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: "Library/Caches/com.apple.dt.Xcode", title: String(localized: "Xcode: кеш"),
            reason: String(localized: "Xcode создаст его заново"), safety: .safe, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: "Library/Developer/CoreSimulator/Caches", title: String(localized: "Симуляторы: кеш"),
            reason: String(localized: "Симуляторы создадут его заново"), safety: .safe, bundleID: "com.apple.iphonesimulator", contents: true),
        Dev(path: "Library/Developer/Xcode/iOS DeviceSupport", title: String(localized: "Xcode: символы iOS-устройств"),
            reason: String(localized: "Скачаются заново при подключении устройства"), safety: .review, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: "Library/Developer/Xcode/watchOS DeviceSupport", title: String(localized: "Xcode: символы часов"),
            reason: String(localized: "Скачаются заново при подключении часов"), safety: .review, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: "Library/Developer/Xcode/Archives", title: String(localized: "Xcode: архивы выпусков"),
            reason: String(localized: "Нужны, чтобы разбирать сбои выпущенных версий"), safety: .review, bundleID: "com.apple.dt.Xcode", contents: true),
        Dev(path: ".npm/_cacache", title: String(localized: "npm: кеш пакетов"),
            reason: String(localized: "npm скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".npm/_npx", title: String(localized: "npx: временные пакеты"),
            reason: String(localized: "npx скачает их заново при запуске"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".npm/_logs", title: String(localized: "npm: журналы"),
            reason: String(localized: "Нужны только для разбора ошибок npm"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".yarn/berry/cache", title: String(localized: "Yarn Berry: кеш пакетов"),
            reason: String(localized: "Yarn скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".pnpm-store", title: String(localized: "pnpm: хранилище пакетов"),
            reason: String(localized: "Файлы общие с проектами, освободится меньше"), safety: .review, bundleID: nil, contents: true),
        Dev(path: "Library/Caches/Yarn", title: String(localized: "Yarn: кеш пакетов"),
            reason: String(localized: "Yarn скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/pnpm/store", title: String(localized: "pnpm: хранилище пакетов"),
            reason: String(localized: "Файлы общие с проектами, освободится меньше"), safety: .review, bundleID: nil, contents: true),
        Dev(path: ".bun/install/cache", title: String(localized: "Bun: кеш пакетов"),
            reason: String(localized: "Bun скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: "Library/Caches/Homebrew", title: String(localized: "Homebrew: скачанные пакеты"),
            reason: String(localized: "Уже установлены; нужны только для переустановки"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: "Library/Caches/pip", title: String(localized: "pip: кеш пакетов"),
            reason: String(localized: "pip скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: ".cache/uv", title: String(localized: "uv: кеш пакетов"),
            reason: String(localized: "uv скачает пакеты заново; первая установка будет дольше"), safety: .review, bundleID: nil, contents: true),
        Dev(path: "Library/Caches/pypoetry", title: String(localized: "Poetry: кеш пакетов"),
            reason: String(localized: "Poetry скачает пакеты заново при установке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/Caches/CocoaPods", title: String(localized: "CocoaPods: кеш"),
            reason: String(localized: "Поды скачаются заново при pod install"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/Caches/pnpm", title: String(localized: "pnpm: кеш"),
            reason: String(localized: "pnpm создаст его заново при установке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/Caches/org.swift.swiftpm", title: String(localized: "SwiftPM: кеш пакетов"),
            reason: String(localized: "Пакеты скачаются заново при сборке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/Caches/node-gyp", title: String(localized: "node-gyp: заголовки Node"),
            reason: String(localized: "Скачаются заново при сборке нативных модулей"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: "Library/Caches/go-build", title: String(localized: "Go: кеш сборки"),
            reason: String(localized: "Go пересоберёт его при следующей сборке"), safety: .safe, bundleID: nil, contents: false),
        Dev(path: ".cache/go-build", title: String(localized: "Go: кеш сборки"),
            reason: String(localized: "Go пересоберёт его при следующей сборке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: "Library/Caches/ms-playwright", title: String(localized: "Playwright: браузеры для тестов"),
            reason: String(localized: "Скачаются заново командой playwright install"), safety: .review, bundleID: nil, contents: false),
        Dev(path: ".cargo/registry/cache", title: String(localized: "Cargo: скачанные пакеты"),
            reason: String(localized: "Cargo скачает пакеты заново при сборке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".cargo/registry/src", title: String(localized: "Cargo: распакованные исходники"),
            reason: String(localized: "Cargo распакует их заново при сборке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".cargo/git", title: String(localized: "Cargo: зависимости из git"),
            reason: String(localized: "Cargo скачает их заново при сборке"), safety: .safe, bundleID: nil, contents: true),
        Dev(path: ".gradle/caches", title: String(localized: "Gradle: кеш"),
            reason: String(localized: "Gradle скачает зависимости заново; первая сборка будет долгой"), safety: .review, bundleID: nil, contents: true),
        Dev(path: "go/pkg/mod/cache/download", title: String(localized: "Go: скачанные модули"),
            reason: String(localized: "Go скачает модули заново при сборке"), safety: .safe, bundleID: nil, contents: true),
    ]

    /// Папки в ~/Library/Caches, которые уже разобраны правилами dev-инструментов (или не наши), — не дублировать в «Кешах».
    static let cachesHandledElsewhere: Set<String> = Set(dev.compactMap { r in
        r.path.hasPrefix("Library/Caches/") ? String(r.path.dropFirst("Library/Caches/".count)) : nil
    }).union([
        // Системные папки Apple без префикса com.apple.
        "CloudKit", "GeoServices", "FamilyCircle", "familycircled", "Metadata", "SiriTTS", "PassKit", "storeassetd",
        // В кеше JetBrains — локальная история правок: целиком не трогаем.
        "JetBrains",
    ])

    /// Кеши, где лежит то, что жалко потерять (музыка офлайн, скачанные модели): только «Проверь».
    static let cachesToReview: [String: String] = [
        "com.spotify.client": String(localized: "Здесь может лежать музыка, скачанная для офлайна"),
        "ru.yandex.desktop.music": String(localized: "Здесь может лежать музыка, скачанная для офлайна"),
    ]

    /// Всё, что сейчас найдено правилами (без размеров).
    static func candidates(home: URL = SafePaths.home) -> [CleanItem] {
        var out: [CleanItem] = []
        let fm = FileManager.default
        for r in dev {
            let dir = home.appendingPathComponent(r.path)
            guard isDir(dir) else { continue }
            let urls: [URL]
            if r.contents {
                urls = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? [])
                    .filter { $0.lastPathComponent != ".DS_Store" }
            } else {
                urls = [dir]
            }
            guard !urls.isEmpty else { continue }
            out.append(CleanItem(category: .dev, title: r.title, reason: r.reason, safety: r.safety, urls: urls, bundleID: r.bundleID))
        }
        out += appCaches(home: home)
        out += logs(home: home)
        // Запрещённый путь убираем из строки, а не прячем всю строку; строку без путей — отбрасываем.
        return out.compactMap { item in
            let ok = item.urls.filter(SafePaths.allowed)
            if ok.count == item.urls.count { return item }
            guard !ok.isEmpty else { return nil }
            return CleanItem(category: item.category, title: item.title, reason: item.reason, safety: item.safety, urls: ok, bundleID: item.bundleID)
        }
    }

    /// По строке на приложение в ~/Library/Caches: папки по идентификатору и по имени («Vivaldi» и
    /// «com.vivaldi.Vivaldi») — одна строка. Системные (com.apple.*) не трогаем.
    private static func appCaches(home: URL) -> [CleanItem] {
        let dir = home.appendingPathComponent("Library/Caches")
        let list = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        var groups: [String: (title: String, bundleID: String?, urls: [URL])] = [:]
        // Чей кеш, понятно, только если такое приложение установлено; иначе — «Проверь».
        var order: [String] = []
        for url in list {
            let name = url.lastPathComponent
            guard isDir(url), !name.hasPrefix("."), !name.hasPrefix("com.apple."), !SafePaths.denied(name),
                  !cachesHandledElsewhere.contains(name), !SafePaths.ownBundles.contains(name) else { continue }
            let id = looksLikeBundleID(name) ? name : appBundleID(named: name)
            // Кеш системного приложения — не наш.
            if let id, let app = appURL(id), app.path.hasPrefix("/System/") || id.hasPrefix("com.apple.") { continue }
            let key = id?.lowercased() ?? name
            if groups[key] == nil { order.append(key); groups[key] = (name, id, []) }
            groups[key]?.urls.append(url)
        }
        return order.compactMap { key in
            guard let g = groups[key], !SafePaths.ownBundles.contains(g.bundleID ?? "") else { return nil }
            if let id = g.bundleID, let why = cachesToReview[id] {
                return CleanItem(category: .caches, title: g.title, reason: why, safety: .review, urls: g.urls, bundleID: id)
            }
            guard let id = g.bundleID, appURL(id) != nil else {
                return CleanItem(category: .caches, title: g.title, reason: String(localized: "Неизвестно, чей это кеш"), safety: .review,
                                 urls: g.urls, bundleID: g.bundleID)
            }
            return CleanItem(category: .caches, title: g.title, reason: String(localized: "Приложение создаст его заново"), safety: .safe,
                             urls: g.urls, bundleID: id)
        }
    }

    /// Идентификатор приложения по имени папки: «Vivaldi» → /Applications/Vivaldi.app → com.vivaldi.Vivaldi.
    private static func appBundleID(named name: String) -> String? {
        for base in ["/Applications", SafePaths.home.appendingPathComponent("Applications").path] {
            let app = URL(fileURLWithPath: base).appendingPathComponent(name + ".app")
            if let id = Bundle(url: app)?.bundleIdentifier { return id }
        }
        return nil
    }

    /// Журналы приложений в ~/Library/Logs — одной строкой.
    private static func logs(home: URL) -> [CleanItem] {
        let dir = home.appendingPathComponent("Library/Logs")
        let list = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.hasPrefix("com.apple.") }
        guard !list.isEmpty else { return [] }
        return [CleanItem(category: .caches, title: String(localized: "Журналы приложений"), reason: String(localized: "Нужны только для разбора сбоев"),
                          safety: .safe, urls: list)]
    }

    /// Установленное приложение по идентификатору (LaunchServices — можно не из главного потока).
    static func appURL(_ id: String) -> URL? {
        (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL])?.first
    }

    static func looksLikeBundleID(_ s: String) -> Bool { s.split(separator: ".").count >= 3 && !s.contains(" ") }

    private static func isDir(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }
}
