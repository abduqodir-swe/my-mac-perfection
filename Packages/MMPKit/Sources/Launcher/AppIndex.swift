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
    let lastUsed: Date?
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
        func add(_ url: URL, utility: Bool) {
            guard url.pathExtension == "app" else { return }
            let b = Bundle(url: url)
            // Фоновые помощники без окна (LSUIElement/LSBackgroundOnly) в меню не нужны.
            if b?.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true { return }
            let id = b?.bundleIdentifier ?? url.path
            guard seen.insert(id).inserted else { return }
            let name = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            let used = MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            out.append(MenuApp(id: id, name: name, url: url, utility: utility, lastUsed: used))
        }
        for (root, utility) in roots {
            for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                if url.pathExtension == "app" {
                    add(url, utility: utility)
                } else if url.lastPathComponent != "Utilities" {
                    for inner in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                        add(inner, utility: utility)
                    }
                }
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
nonisolated struct MenuLayout: Codable, Sendable {
    var pages: [[MenuEntry]] = []
    var hidden: Set<String> = []

    /// Сверить с установленными: убрать пропавшие, добавить новые, разложить по `perPage`.
    mutating func reconcile(with apps: [MenuApp], perPage: Int) {
        let known = Set(apps.map(\.id))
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
        let fresh = apps.filter { !placed.contains($0.id) }
        if pages.isEmpty {
            // Первый запуск: как в старом меню — приложения по имени, утилиты в папке «Другие».
            let main = fresh.filter { !$0.utility }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let utils = fresh.filter(\.utility).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var flat: [MenuEntry] = main.map { .app($0.id) }
            if !utils.isEmpty { flat.append(.folder(MenuFolder(id: "other", name: "Другие", apps: utils.map(\.id)))) }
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

    static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "mmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app-menu.json")
    }

    static func load() -> MenuLayout {
        guard let d = try? Data(contentsOf: file), let l = try? JSONDecoder().decode(MenuLayout.self, from: d) else { return MenuLayout() }
        return l
    }

    func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: Self.file, options: .atomic)
    }
}
