import CoreGraphics
import Foundation

/// Сшивка кадров прокрутки. Каждый новый кадр сравнивается с прошлым по хешам строк пикселей:
/// одинаковые уникальные строки «голосуют» за сдвиг, побеждает самый частый. Снизу добавляются только
/// новые строки. Неподвижный низ (закреплённый подвал сайта) не повторяется — он дописывается один раз в конце.
nonisolated final class Stitcher: @unchecked Sendable {
    private(set) var strips: [CGImage] = []
    private(set) var height = 0
    private(set) var width = 0
    private var last: (image: CGImage, hashes: [UInt64])?
    /// Высота неподвижного низа (подвала) в пикселях.
    private var footer = 0
    private var footerFixed = false
    /// Высота неподвижного верха (закреплённой шапки) — после пропуска её не повторяем.
    private var header = 0
    /// С какого момента кадры не сходятся с последним сшитым.
    private var lostSince: Date?
    /// Сколько ждать возврата прокрутки, прежде чем продолжить с пропуском.
    static let resumeAfter: TimeInterval = 1.0
    /// Сколько раз прокрутка обгоняла снимки.
    private(set) var gaps = 0

    enum Result: Equatable {
        /// Снимок вырос: сдвиг и его доля от видимой высоты (для подсказки «медленнее»).
        case grew(dy: Int, share: Double)
        /// Ничего не сдвинулось.
        case same
        /// Прокрутили вверх, выше уже снятого.
        case up
        /// Кадр другой, но с последним снятым не сходится: прокрутка обогнала снимки.
        case lost
        /// Возврата не дождались: продолжили с текущего кадра, на месте пропуска — полоса-разрыв.
        case resumed
    }
    static let maxHeight = 40_000

    var full: Bool { height >= Self.maxHeight }

    /// Добавить кадр. Новый кадр сравнивается с последним сшитым. Если не сходится (прокрутка обогнала снимки),
    /// ничего не пришивается и последний сшитый не меняется: стоит вернуться чуть выше — и сшивка продолжится
    /// ровно с того места, без рваных строк.
    @discardableResult
    func add(_ img: CGImage, now: Date = Date()) -> Result {
        guard let hashes = Self.rowHashes(img) else { return .same }
        guard let prev = last, prev.image.width == img.width, prev.image.height == img.height else {
            if last == nil {
                strips = [img]
                width = img.width
                height = img.height
                last = (img, hashes)
                return .grew(dy: 0, share: 0)
            }
            return .same
        }
        let h = img.height
        guard let dy = Self.offset(prev.hashes, hashes) else {
            guard Self.changed(prev.hashes, hashes) else { return .same }
            // Ждём возврата прокрутки секунду; не вернулись — продолжаем отсюда, отметив пропуск.
            if let since = lostSince, now.timeIntervalSince(since) >= Self.resumeAfter {
                resume(img, hashes)
                lostSince = nil
                return .resumed
            }
            if lostSince == nil { lostSince = now; gaps += 1 }
            return .lost
        }
        lostSince = nil
        if dy < 0 { return .up }
        if dy == 0 { return .same }
        // Неподвижный низ (закреплённый подвал): строки, совпадающие на тех же местах в обоих кадрах.
        // Границу задаём один раз, на первом сдвиге, и дальше не меняем: важна не точность (над подвалом
        // могут случайно совпасть пустые строки страницы), а то, что каждый кадр режется одинаково —
        // тогда полосы идут встык, а низ последнего кадра в конце продолжает страницу.
        if !footerFixed {
            footerFixed = true
            var f = 0
            while f < h / 3, prev.hashes[h - 1 - f] == hashes[h - 1 - f] { f += 1 }
            footer = f
            var t = 0
            while t < h / 3, prev.hashes[t] == hashes[t] { t += 1 }
            header = t
            if f > 0, let first = strips.first,
               let cut = first.cropping(to: CGRect(x: 0, y: 0, width: first.width, height: first.height - f)) {
                strips[0] = cut
                height -= f
            }
        }
        let bottom = h - footer
        let top = max(bottom - dy, 0)
        guard bottom > top, let strip = img.cropping(to: CGRect(x: 0, y: top, width: img.width, height: bottom - top)) else { return .same }
        strips.append(strip)
        height += strip.height
        last = (img, hashes)
        return .grew(dy: dy, share: Double(dy) / Double(max(bottom, 1)))
    }

    /// Продолжить с кадра после пропуска: полоса-разрыв, затем кадр без шапки и подвала.
    private func resume(_ img: CGImage, _ hashes: [UInt64]) {
        let top = header, bottom = img.height - footer
        if let mark = Self.gapMark(width: img.width) {
            strips.append(mark)
            height += mark.height
        }
        if bottom > top, let body = img.cropping(to: CGRect(x: 0, y: top, width: img.width, height: bottom - top)) {
            strips.append(body)
            height += body.height
        }
        last = (img, hashes)
    }

    /// Полоса-разрыв: светлый фон и пунктир цветом «Захвата» — видно, что здесь кусок пропущен.
    static func gapMark(width: Int) -> CGImage? {
        let h = 24
        guard let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: h))
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.353, blue: 0.31, alpha: 1))
        ctx.setLineWidth(3)
        ctx.setLineDash(phase: 0, lengths: [14, 9])
        ctx.move(to: CGPoint(x: 0, y: CGFloat(h) / 2))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: CGFloat(h) / 2))
        ctx.strokePath()
        return ctx.makeImage()
    }

    /// Готовый снимок: полосы сверху вниз и подвал из последнего кадра.
    func compose() -> CGImage? {
        guard width > 0 else { return nil }
        var parts = strips
        if footer > 0, let l = last?.image,
           let foot = l.cropping(to: CGRect(x: 0, y: l.height - footer, width: l.width, height: footer)) {
            parts.append(foot)
        }
        let total = parts.reduce(0) { $0 + $1.height }
        guard let ctx = CGContext(data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        var y = total
        for p in parts {
            y -= p.height
            ctx.draw(p, in: CGRect(x: 0, y: y, width: p.width, height: p.height))
        }
        return ctx.makeImage()
    }

    /// Уменьшенный снимок для превью (ширина `w` пикселей).
    func preview(width w: Int) -> CGImage? {
        guard width > 0 else { return nil }
        let s = CGFloat(w) / CGFloat(width)
        let total = max(Int(CGFloat(height + footer) * s), 1)
        guard let ctx = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: total))
        var y = CGFloat(total)
        for p in strips {
            let ph = CGFloat(p.height) * s
            y -= ph
            // С нахлёстом в пиксель: на дробных границах иначе проступают светлые швы.
            ctx.draw(p, in: CGRect(x: 0, y: y - 1, width: CGFloat(w), height: ph + 1))
        }
        return ctx.makeImage()
    }

    // MARK: Хеши строк и сдвиг

    static func rowHashes(_ img: CGImage) -> [UInt64]? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let bytes = data.bindMemory(to: UInt32.self, capacity: w * h)
        var out = [UInt64](repeating: 0, count: h)
        // Строки в буфере идут сверху вниз (контекст без переворота: первая строка памяти — верх картинки).
        for y in 0..<h {
            var hash: UInt64 = 0xcbf29ce484222325
            let row = bytes + y * w
            for x in 0..<w {
                hash = (hash ^ UInt64(row[x] & 0x00FF_FFFF)) &* 0x100000001b3
            }
            out[y] = hash
        }
        return out
    }

    /// Кадры заметно различаются (больше трети строк не на своих местах).
    static func changed(_ a: [UInt64], _ b: [UInt64]) -> Bool {
        guard a.count == b.count else { return true }
        return zip(a, b).filter { $0 != $1 }.count > a.count / 3
    }

    /// Насколько содержимое уехало вверх между кадрами (в пикселях, вверх — отрицательно). nil — не понять.
    static func offset(_ a: [UInt64], _ b: [UInt64]) -> Int? {
        var countA: [UInt64: Int] = [:], countB: [UInt64: Int] = [:], posB: [UInt64: Int] = [:]
        for h in a { countA[h, default: 0] += 1 }
        for (i, h) in b.enumerated() { countB[h, default: 0] += 1; posB[h] = i }
        var votes: [Int: Int] = [:]
        for (ya, h) in a.enumerated() where countA[h] == 1 && countB[h] == 1 {
            let dy = ya - posB[h]!
            votes[dy, default: 0] += 1
        }
        // Неподвижные строки (шапка, подвал) голосуют за 0 — их не считаем. Победитель должен набрать
        // хотя бы 6 голосов и втрое опережать следующий сдвиг: иначе это случайные совпадения.
        let moving = votes.filter { $0.key != 0 }.sorted { $0.value > $1.value }
        guard let best = moving.first, best.value >= 6 else { return nil }
        if moving.count > 1, best.value < moving[1].value * 3 { return nil }
        // Проверка всем перекрытием: подвижные строки должны почти все совпасть со сдвигом.
        // Ошибочный сдвиг дал бы рваные строки на стыке — лучше не пришить кадр, чем пришить криво.
        let dy = best.key, n = a.count
        var match = 0, miss = 0
        for y in 0..<n {
            let ya = y + dy
            // Только подвижные строки: неподвижные (шапка, подвал) на любой из двух позиций не в счёт.
            guard ya >= 0, ya < n, b[y] != a[y], a[ya] != b[ya] else { continue }
            if a[ya] == b[y] { match += 1 } else { miss += 1 }
        }
        guard match + miss > 0, Double(match) / Double(match + miss) >= 0.85 else { return nil }
        return dy
    }
}
