import Foundation

/// Раздел очистки (боковое меню).
nonisolated enum CleanCategory: String, CaseIterable, Identifiable, Sendable {
    case dev, caches, large, duplicates
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dev: String(localized: "Dev-мусор")
        case .caches: String(localized: "Кеши")
        case .large: String(localized: "Большие файлы")
        case .duplicates: String(localized: "Дубликаты")
        }
    }

    var symbol: String {
        switch self {
        case .dev: "hammer"
        case .caches: "archivebox"
        case .large: "doc.zipper"
        case .duplicates: "square.on.square"
        }
    }
}

/// Как убирать: в Корзину или (симуляторы) через simctl — насовсем.
nonisolated enum CleanAction: Sendable, Hashable {
    case trash
    case simDevice(String)
    case simRuntime(String)

    var isPermanent: Bool { self != .trash }
}

/// Насколько уверены, что удалить можно: «Безопасно» отмечено сразу, «Проверь» — только руками.
nonisolated enum Safety: Sendable {
    case safe, review
}

/// Находка: одна строка списка. Всё, что в `urls`, при очистке уходит в Корзину.
nonisolated struct CleanItem: Identifiable, Sendable, Hashable {
    let id: String
    let category: CleanCategory
    let title: String
    /// Одна строка: почему это можно удалить.
    let reason: String
    let safety: Safety
    let urls: [URL]
    var size: Int64
    /// Приложение-владелец: его надо закрыть перед очисткой; по нему же значок и имя.
    let bundleID: String?
    /// Дубликаты: все копии группы (в `urls` — все, кроме оставляемой).
    var copies: [URL] = []
    /// Дубликаты: размер и время изменения каждой копии при поиске (по пути).
    var stamps: [String: FileStamp] = [:]
    var action: CleanAction = .trash

    /// Файлы пользователя (большие, дубликаты) — своя проверка путей, не как у кешей.
    var isUserFile: Bool { category == .large || category == .duplicates }

    init(category: CleanCategory, title: String, reason: String, safety: Safety, urls: [URL], bundleID: String? = nil, size: Int64 = 0,
         key: String? = nil) {
        id = key ?? urls.map(\.path).joined(separator: "|")
        self.category = category
        self.title = title
        self.reason = reason
        self.safety = safety
        self.urls = urls
        self.bundleID = bundleID
        self.size = size
    }
}

nonisolated enum Bytes {
    /// «1,4 ГБ», «878 МБ» — как в Finder (десятичные единицы).
    static func text(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return f.string(fromByteCount: n)
    }
}
