import AppKit
import CoreServices
import Foundation

/// Приложение в меню.
nonisolated struct MenuApp: Identifiable, Sendable, Hashable {
    /// Идентификатор приложения (или путь, если его нет) — по нему хранится раскладка.
    let id: String
    let name: String
    let url: URL
    /// Из «Утилит» — по умолчанию в папке «Другие», как в старом меню.
    let utility: Bool
    /// Настоящий путь (без ссылок) — узнать приложение, которое только что запустили.
    let realPath: String
    /// Категория из Info.plist (LSApplicationCategoryType) — для имени новой папки.
    let category: String?
}

/// Какие приложения показывать: пользовательские и системные, с утилитами; на уровень глубже — папки-наборы.
nonisolated enum AppIndex {
    static let roots: [(String, Bool)] = [
        ("/Applications", false), ("/System/Applications", false),
        ("/Applications/Utilities", true), ("/System/Applications/Utilities", true),
        (NSHomeDirectory() + "/Applications", false),
    ]

    static func scan() -> [MenuApp] {
        let fm = FileManager.default
        var out: [MenuApp] = []
        var seen = Set<String>()
        // Одно и то же приложение под разными путями (ссылка) — один раз; вторая настоящая копия — отдельным значком.
        var seenPaths = Set<String>()
        func add(_ url: URL, utility: Bool) {
            guard url.pathExtension == "app" else { return }
            let b = Bundle(url: url)
            // Фоновые помощники без окна (LSUIElement/LSBackgroundOnly) в меню не нужны.
            if b?.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true { return }
            let real = url.resolvingSymlinksInPath().path
            guard seenPaths.insert(real).inserted else { return }
            // Первая копия держит идентификатор (по нему хранится раскладка), следующая — свой путь.
            var id = b?.bundleIdentifier ?? url.path
            if !seen.insert(id).inserted {
                id = url.path
                guard seen.insert(id).inserted else { return }
            }
            let name = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            out.append(MenuApp(id: id, name: name, url: url, utility: utility, realPath: real,
                               category: b?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String))
        }
        func list(_ path: String) -> [URL] {
            ((try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .sorted { $0.path < $1.path }
        }
        for (root, utility) in roots {
            // По имени: порядок обхода не должен менять, какая копия получит идентификатор.
            for url in list(root) {
                if url.pathExtension == "app" {
                    add(url, utility: utility)
                } else if url.lastPathComponent != "Utilities" {
                    for inner in list(url.path) {
                        add(inner, utility: utility)
                    }
                }
            }
        }
        return out
    }

    /// Когда приложения открывали в последний раз (Spotlight) — для «Недавних» и порядка в поиске.
    static func lastUsed(_ apps: [(id: String, url: URL)]) -> [String: Date] {
        var out: [String: Date] = [:]
        for a in apps {
            if let d = MDItemCreateWithURL(nil, a.url as CFURL).flatMap({ MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }) {
                out[a.id] = d
            }
        }
        return out
    }
}

/// Элемент раскладки: приложение или папка.
nonisolated enum MenuEntry: Codable, Hashable, Sendable {
    case app(String)
    case folder(MenuFolder)

    var id: String {
        switch self {
        case let .app(id): id
        case let .folder(f): "folder:" + f.id
        }
    }
}

nonisolated struct MenuFolder: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var apps: [String]
}

/// Раскладка: страницы, папки, скрытые. Хранится в Application Support; новые приложения — в конец,
/// пропавшие — убираются.
nonisolated struct MenuLayout: Codable, Sendable, Equatable {
    var pages: [[MenuEntry]] = []
    var hidden: Set<String> = []

    /// Сверить с установленными: убрать пропавшие, добавить новые, разложить по `perPage`.
    mutating func reconcile(with apps: [MenuApp], perPage: Int) {
        // Скрытые в раскладке не лежат — их место освобождается; вернули — встают в конец.
        let known = Set(apps.map(\.id)).subtracting(hidden)
        var placed = Set<String>()
        for p in pages.indices {
            pages[p] = pages[p].compactMap { e in
                switch e {
                case let .app(id):
                    guard known.contains(id), placed.insert(id).inserted else { return nil }
                    return e
                case var .folder(f):
                    f.apps = f.apps.filter { known.contains($0) && placed.insert($0).inserted }
                    if f.apps.isEmpty { return nil }
                    if f.apps.count == 1 { return .app(f.apps[0]) }
                    return .folder(f)
                }
            }
        }
        pages.removeAll { $0.isEmpty }
        let fresh = apps.filter { !placed.contains($0.id) && !hidden.contains($0.id) }
        if pages.isEmpty {
            // Первый запуск: как в старом меню — приложения по имени, утилиты в папке «Другие».
            let main = fresh.filter { !$0.utility }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let utils = fresh.filter(\.utility).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var flat: [MenuEntry] = main.map { .app($0.id) }
            if !utils.isEmpty { flat.append(.folder(MenuFolder(id: "other", name: String(localized: "Другие"), apps: utils.map(\.id)))) }
            pages = stride(from: 0, to: flat.count, by: perPage).map { Array(flat[$0..<min($0 + perPage, flat.count)]) }
            return
        }
        // Новые — в конец, на последнюю страницу (или новую).
        for a in fresh.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            if pages[pages.count - 1].count >= perPage { pages.append([]) }
            pages[pages.count - 1].append(.app(a.id))
        }
    }

    /// Разложить по страницам заново в том же порядке: сетка стала больше или меньше — страницы заполняются плотно.
    mutating func reflow(perPage: Int) {
        let flat = pages.flatMap { $0 }
        pages = stride(from: 0, to: flat.count, by: max(perPage, 1)).map { Array(flat[$0..<min($0 + perPage, flat.count)]) }
    }

    // MARK: Правка (перетаскивание, папки, скрытие)

    var flat: [MenuEntry] { pages.flatMap { $0 } }

    /// Убрать элемент: приложение — откуда угодно (и из папки), папку — целиком. Возвращает убранное.
    @discardableResult
    mutating func remove(_ entryID: String) -> MenuEntry? {
        for p in pages.indices {
            if let i = pages[p].firstIndex(where: { $0.id == entryID }) { return pages[p].remove(at: i) }
            for i in pages[p].indices {
                guard case var .folder(f) = pages[p][i], let k = f.apps.firstIndex(of: entryID) else { continue }
                f.apps.remove(at: k)
                // В папке осталось одно приложение — папка распадается.
                pages[p][i] = f.apps.count == 1 ? .app(f.apps[0]) : .folder(f)
                return .app(entryID)
            }
        }
        return nil
    }

    /// Поставить на место `index` в общем порядке (страница × размер страницы + место на ней).
    mutating func insert(_ e: MenuEntry, at index: Int, perPage: Int) {
        var f = flat
        f.insert(e, at: min(max(index, 0), f.count))
        pages = stride(from: 0, to: f.count, by: max(perPage, 1)).map { Array(f[$0..<min($0 + perPage, f.count)]) }
    }

    func position(of entryID: String) -> Int? { flat.firstIndex { $0.id == entryID } }

    /// Бросили приложение на значок: на приложение — новая папка на его месте, на папку — в неё.
    mutating func combine(_ appID: String, onto targetID: String, name: String, perPage: Int) {
        guard appID != targetID, remove(appID) != nil else { return }
        for p in pages.indices {
            guard let i = pages[p].firstIndex(where: { $0.id == targetID }) else { continue }
            switch pages[p][i] {
            case let .app(t):
                pages[p][i] = .folder(MenuFolder(id: UUID().uuidString, name: name, apps: [t, appID]))
            case var .folder(f):
                f.apps.append(appID)
                pages[p][i] = .folder(f)
            }
            reflow(perPage: perPage)
            return
        }
        // Цели уже нет — вернуть в конец.
        insert(.app(appID), at: flat.count, perPage: perPage)
    }

    mutating func renameFolder(_ id: String, _ name: String) {
        for p in pages.indices {
            for i in pages[p].indices {
                guard case var .folder(f) = pages[p][i], f.id == id else { continue }
                f.name = name
                pages[p][i] = .folder(f)
            }
        }
    }

    /// Достать из папки — встаёт сразу после неё.
    mutating func takeOut(_ appID: String, from folderID: String, perPage: Int) {
        guard let at = position(of: "folder:" + folderID) else { return }
        remove(appID)
        let after = position(of: "folder:" + folderID).map { $0 + 1 } ?? at
        insert(.app(appID), at: after, perPage: perPage)
    }

    mutating func hide(_ appID: String, perPage: Int) {
        remove(appID)
        hidden.insert(appID)
        reflow(perPage: perPage)
    }

    static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "mmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app-menu.json")
    }

    static func load() -> MenuLayout {
        guard let d = try? Data(contentsOf: file), var l = try? JSONDecoder().decode(MenuLayout.self, from: d) else { return MenuLayout() }
        l.localizeDefaultNames()
        return l
    }

    func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: Self.file, options: .atomic)
    }
}

nonisolated extension MenuLayout {
    /// Папки с именами по умолчанию («Другие», «Игры»…) созданы на языке, который был тогда; после смены языка
    /// интерфейса показываем их на текущем. Имена, которые пользователь задал сам, не трогаем.
    mutating func localizeDefaultNames() {
        let keys: [String.LocalizationValue] = ["Другие", "Папка", "Игры", "Разработка", "Продуктивность", "Утилиты", "Общение",
            "Развлечения", "Графика", "Фото", "Видео", "Музыка", "Образование", "Бизнес", "Финансы", "Новости", "Справочники",
            "Стиль жизни", "Путешествия", "Погода", "Здоровье", "Медицина", "Спорт"]
        var map: [String: String] = [:]
        for k in keys {
            let current = String(localized: k)
            for lang in ["ru", "en"] {
                var r = LocalizedStringResource(k); r.locale = Locale(identifier: lang)
                map[String(localized: r)] = current
            }
        }
        for p in pages.indices {
            for i in pages[p].indices {
                guard case var .folder(f) = pages[p][i], let name = map[f.name], name != f.name else { continue }
                f.name = name
                pages[p][i] = .folder(f)
            }
        }
    }
}
