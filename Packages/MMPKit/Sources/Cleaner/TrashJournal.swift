import Core
import Foundation

/// Одна очистка: что откуда ушло в Корзину. По ней — «Отменить прошлую очистку».
nonisolated struct CleanRecord: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let original: String
        let trashed: String
        let size: Int64
    }

    let date: Date
    var entries: [Entry]
    var undone: Bool
    var size: Int64 { entries.reduce(0) { $0 + $1.size } }
}

/// Результат очистки или отмены.
nonisolated struct TrashOutcome: Sendable {
    var moved: [CleanRecord.Entry] = []
    var failed: [(path: String, why: String)] = []
    var freed: Int64 { moved.reduce(0) { $0 + $1.size } }
}

/// Только в Корзину: безвозвратного удаления нет. Каждый путь проверяется прямо перед перемещением.
nonisolated enum TrashMover {
    static func trash(_ items: [CleanItem]) -> TrashOutcome {
        var out = TrashOutcome()
        var done = Set<String>()
        let chosen = items.filter { $0.action == .trash }
        // Всё, что уходит в Корзину в этот раз.
        let leaving = Set(chosen.flatMap(\.urls).map(Leftovers.realPath))
        for item in chosen {
            if item.category == .duplicates, let why = keptProblem(item, leaving: leaving) {
                for url in item.urls { out.failed.append((url.path, why)) }
                continue
            }
            for url in item.urls {
                // Один файл может быть и в «Больших», и в «Дубликатах» — второй раз не трогаем.
                guard done.insert(url.path).inserted else { continue }
                do {
                    let real = item.isUserFile ? try SafePaths.checkUserFile(url) : try SafePaths.check(url)
                    let size = Sizer.size(of: real)
                    var result: NSURL?
                    try FileManager.default.trashItem(at: real, resultingItemURL: &result)
                    out.moved.append(.init(original: SafePaths.short(real.path), trashed: SafePaths.short((result as URL?)?.path ?? ""), size: size))
                } catch {
                    out.failed.append((url.path, "\(error)"))
                }
            }
        }
        return out
    }

    /// Дубликаты: оставляемая копия должна быть на месте, не уходить в Корзину вместе с остальными
    /// (например, из «Больших файлов»), и все копии — такие же, как при поиске. Иначе группу не трогаем.
    static func keptProblem(_ item: CleanItem, leaving: Set<String>) -> String? {
        let kept = item.copies.filter { !item.urls.contains($0) }
        guard kept.count == 1, let keep = kept.first else { return String(localized: "Копии изменились после поиска — группа пропущена") }
        if leaving.contains(Leftovers.realPath(keep)) { return String(localized: "Оставляемая копия тоже выбрана к удалению — группа пропущена") }
        guard let now = FileStamp.of(keep.path) else { return String(localized: "Оставляемой копии нет на месте — группа пропущена") }
        guard item.stamps[keep.path] == now,
              item.urls.allSatisfy({ u in item.stamps[u.path].map { $0 == FileStamp.of(u.path) } ?? false }) else {
            return String(localized: "Копии изменились после поиска — группа пропущена")
        }
        return nil
    }

    /// Вернуть из Корзины то, что ещё там и чьё место свободно.
    static func restore(_ record: CleanRecord) -> TrashOutcome {
        var out = TrashOutcome()
        let fm = FileManager.default
        for e in record.entries {
            let trashed = SafePaths.expand(e.trashed), original = SafePaths.expand(e.original)
            guard !trashed.isEmpty, fm.fileExists(atPath: trashed) else {
                out.failed.append((e.original, String(localized: "Уже нет в Корзине")))
                continue
            }
            guard !fm.fileExists(atPath: original) else {
                out.failed.append((e.original, String(localized: "На этом месте уже есть новый файл")))
                continue
            }
            do {
                try fm.createDirectory(at: URL(fileURLWithPath: original).deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(atPath: trashed, toPath: original)
                out.moved.append(e)
            } catch {
                out.failed.append((e.original, error.localizedDescription))
            }
        }
        return out
    }
}

/// Журнал очисток: последние 20, файл в Application Support. Пути — от «~», без имени пользователя.
final class CleanJournal {
    nonisolated deinit {}
    private(set) var records: [CleanRecord] = []
    private let file: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Log.subsystem, isDirectory: true).appendingPathComponent("Cleaner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("journal.json")
        if let data = try? Data(contentsOf: file) {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            records = (try? d.decode([CleanRecord].self, from: data)) ?? []
        }
    }

    /// Последняя очистка, которую ещё можно отменить.
    var undoable: CleanRecord? { records.last.flatMap { $0.undone || $0.entries.isEmpty ? nil : $0 } }

    func add(_ r: CleanRecord) {
        guard !r.entries.isEmpty else { return }
        records.append(r)
        if records.count > 20 { records.removeFirst(records.count - 20) }
        save()
    }

    /// После отмены: вернулось всё (remaining пуст) — запись отменена; нет — в ней остаётся невозвращённое.
    func finishUndo(_ r: CleanRecord, remaining: [CleanRecord.Entry]) {
        guard let i = records.lastIndex(where: { $0.date == r.date && $0.entries.count == r.entries.count && !$0.undone }) else { return }
        if remaining.isEmpty { records[i].undone = true } else { records[i].entries = remaining }
        save()
    }

    private func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted]
        try? e.encode(records).write(to: file, options: .atomic)
    }
}
