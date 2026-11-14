import Foundation

/// Поиск по истории: точный, нечёткий, регулярное выражение и смешанный
/// (сначала точный, если ничего — нечёткий).
enum ClipSearch {
    struct Result: Identifiable {
        let item: ClipItem
        let ranges: [Range<String.Index>]   // что подсветить в заголовке
        var id: Int64 { item.id }
    }

    static func run(_ query: String, in items: [ClipItem], mode: String) -> [Result] {
        let sorted = order(items)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sorted.map { Result(item: $0, ranges: []) } }
        switch mode {
        case "fuzzy": return fuzzy(q, sorted)
        case "regexp": return regexp(q, sorted)
        case "mixed":
            let e = exact(q, sorted)
            return e.isEmpty ? fuzzy(q, sorted) : e
        default: return exact(q, sorted)
        }
    }

    /// Сортировка из настроек; закреплённые — сверху или снизу.
    static func order(_ items: [ClipItem]) -> [ClipItem] {
        let by: (ClipItem, ClipItem) -> Bool = switch ClipPrefs.sortBy {
        case "firstCopied": { $0.firstCopiedAt > $1.firstCopiedAt }
        case "copies": { ($0.copies, $0.lastCopiedAt) > ($1.copies, $1.lastCopiedAt) }
        default: { $0.lastCopiedAt > $1.lastCopiedAt }
        }
        let pinned = items.filter { $0.pin != nil }.sorted { ($0.pin ?? "") < ($1.pin ?? "") }
        let rest = items.filter { $0.pin == nil }.sorted(by: by)
        return ClipPrefs.pinsAtTop ? pinned + rest : rest + pinned
    }

    private static func exact(_ q: String, _ items: [ClipItem]) -> [Result] {
        items.compactMap { item in
            var ranges: [Range<String.Index>] = []
            var from = item.title.startIndex
            while let r = item.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<item.title.endIndex) {
                ranges.append(r); from = r.upperBound
            }
            return ranges.isEmpty ? nil : Result(item: item, ranges: ranges)
        }
    }

    private static func regexp(_ q: String, _ items: [ClipItem]) -> [Result] {
        guard let re = try? Regex(q).ignoresCase() else { return [] }
        return items.compactMap { item in
            let ranges = item.title.matches(of: re).map(\.range).filter { !$0.isEmpty }
            return ranges.isEmpty ? nil : Result(item: item, ranges: ranges)
        }
    }

    /// Нечёткий: буквы запроса идут по порядку, не обязательно подряд. Выше — где совпадения кучнее и раньше.
    private static func fuzzy(_ q: String, _ items: [ClipItem]) -> [Result] {
        let needle = Array(q.lowercased())
        var scored: [(Result, Int)] = []
        for item in items {
            let hay = item.title.lowercased()
            var idx = hay.startIndex, k = 0, score = 0, last: String.Index?
            var ranges: [Range<String.Index>] = []
            while idx < hay.endIndex, k < needle.count {
                if hay[idx] == needle[k] {
                    let orig = item.title.index(item.title.startIndex, offsetBy: hay.distance(from: hay.startIndex, to: idx),
                                                limitedBy: item.title.endIndex) ?? item.title.endIndex
                    if orig < item.title.endIndex { ranges.append(orig..<item.title.index(after: orig)) }
                    score += (last.map { hay.index(after: $0) == idx } ?? false) ? 3 : 1
                    last = idx; k += 1
                }
                idx = hay.index(after: idx)
            }
            if k == needle.count { scored.append((Result(item: item, ranges: ranges), score)) }
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
