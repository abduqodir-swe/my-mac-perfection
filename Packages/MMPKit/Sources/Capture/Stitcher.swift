import CoreGraphics
import Foundation

/// Сшивка кадров прокрутки. Кадр сводится к таблице «строка × 48 колонок» средней яркости; сдвиг между кадрами —
/// тот, при котором разница яркости строк меньше всего (нечётко: сглаживание текста при плавной прокрутке не мешает).
/// Неподвижные колонки (боковая панель внутри области) и неподвижные строки (шапка, подвал, пустые строки)
/// в поиске не участвуют. Новые строки берутся у линии среза посередине кадра.
nonisolated final class Stitcher: @unchecked Sendable {
    private(set) var strips: [CGImage] = []
    private(set) var height = 0
    private(set) var width = 0
    private var last: Frame?
    /// Прокручиваемые колонки (без неподвижной боковой панели у края), в пикселях. nil — вся ширина.
    private(set) var columns: Range<Int>?
    private var columnsFixed = false
    private var headerFixed = false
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

    /// Линия среза — доля высоты кадра. Новые строки берутся сразу над ней: туда не дотягиваются ни
    /// закреплённая шапка, ни подвал, ни полупрозрачное поле ввода (сквозь него текст «едет» вместе со
    /// страницей, и по строкам его от страницы не отличить). Низ последнего кадра — один раз в конце.
    static let cutShare = 0.62
    private var cut = 0

    /// Добавить кадр. Новый кадр сравнивается с последним сшитым. Не сходится (прокрутка обогнала снимки) —
    /// секунду ждём возврата: вернулись — дошиваем без шва; нет — продолжаем отсюда, отметив пропуск.
    @discardableResult
    func add(_ img: CGImage, now: Date = Date()) -> Result {
        guard let frame = Frame(img) else { return .same }
        guard let prev = last, prev.w == frame.w, prev.h == frame.h else {
            if last == nil {
                cut = max(Int(Double(img.height) * Self.cutShare), 1)
                guard let top = img.cropping(to: CGRect(x: 0, y: 0, width: img.width, height: cut)) else { return .same }
                strips = [top]
                width = img.width
                height = cut
                last = frame
                return .grew(dy: 0, share: 0)
            }
            return .same
        }
        let h = frame.h
        let m = Self.match(prev, frame)
        guard let dy = m.dy else {
            guard m.changed else { return .same }
            if let since = lostSince, now.timeIntervalSince(since) >= Self.resumeAfter {
                resume(frame)
                lostSince = nil
                return .resumed
            }
            if lostSince == nil { lostSince = now; gaps += 1 }
            return .lost
        }
        lostSince = nil
        if dy < 0 { return .up }
        if dy == 0 { return .same }
        if !headerFixed {
            // Закреплённая шапка: неподвижные строки сверху — после пропуска её не повторяем.
            headerFixed = true
            var t = 0
            while t < h / 3, Self.rowStill(prev, frame, t, m.bands) { t += 1 }
            header = min(t, cut - 1)
        }
        if !columnsFixed {
            columnsFixed = true
            columns = Self.scrollingColumns(prev, frame, rows: (0..<h).map { !Self.rowStill(prev, frame, $0, m.bands) })
        }
        // Сдвиг больше, чем строк между шапкой и линией среза: новые строки залезли бы в шапку — это пропуск.
        guard dy <= cut - header, let strip = img.cropping(to: CGRect(x: 0, y: cut - dy, width: img.width, height: dy)) else {
            if lostSince == nil { lostSince = now; gaps += 1 }
            return .lost
        }
        strips.append(strip)
        height += dy
        last = frame
        return .grew(dy: dy, share: Double(dy) / Double(max(cut - header, 1)))
    }

    /// Продолжить с кадра после пропуска: полоса-разрыв, затем кадр от шапки до линии среза.
    private func resume(_ frame: Frame) {
        if let mark = Self.gapMark(width: frame.w) {
            strips.append(mark)
            height += mark.height
        }
        if cut > header, let body = frame.image.cropping(to: CGRect(x: 0, y: header, width: frame.w, height: cut - header)) {
            strips.append(body)
            height += body.height
        }
        last = frame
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

    /// Готовый снимок: полосы сверху вниз и низ последнего кадра от линии среза (с подвалом, если он есть).
    /// Неподвижная боковая панель у края области отрезается.
    func compose() -> CGImage? {
        guard width > 0 else { return nil }
        var parts = strips
        if let l = last?.image, l.height > cut,
           let tail = l.cropping(to: CGRect(x: 0, y: cut, width: l.width, height: l.height - cut)) {
            parts.append(tail)
        }
        let total = parts.reduce(0) { $0 + $1.height }
        let cols = columns ?? 0..<width
        guard let ctx = CGContext(data: nil, width: cols.count, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        var y = total
        for p in parts {
            y -= p.height
            ctx.draw(p, in: CGRect(x: -cols.lowerBound, y: y, width: p.width, height: p.height))
        }
        return ctx.makeImage()
    }

    /// Уменьшенный снимок для превью (ширина `w` пикселей).
    func preview(width w: Int) -> CGImage? {
        guard width > 0 else { return nil }
        let cols = columns ?? 0..<width
        let s = CGFloat(w) / CGFloat(cols.count)
        let total = max(Int(CGFloat(height) * s), 1)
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
            ctx.draw(p, in: CGRect(x: -CGFloat(cols.lowerBound) * s, y: y - 1, width: CGFloat(p.width) * s, height: ph + 1))
        }
        return ctx.makeImage()
    }

    // MARK: Кадр и сравнение

    /// Кадр для сравнения: яркость пикселей и таблица «строка × колонка» средней яркости.
    struct Frame {
        static let bands = 48
        let image: CGImage
        let w: Int, h: Int
        /// Яркость, w × h, строки сверху вниз.
        let luma: [UInt8]
        /// Средняя яркость строки в каждой из `bands` колонок (без крайних 3 % ширины), h × bands.
        let cells: [Float]

        init?(_ img: CGImage) {
            let w = img.width, h = img.height
            guard w >= Frame.bands, h > 8 else { return nil }
            var luma = [UInt8](repeating: 0, count: w * h)
            let ok = luma.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            let B = Frame.bands
            let x0 = w * 3 / 100, x1 = max(w - w * 3 / 100, x0 + B)
            let bw = Float(x1 - x0) / Float(B)
            var cells = [Float](repeating: 0, count: h * B)
            luma.withUnsafeBufferPointer { l in
                for y in 0..<h {
                    let row = y * w
                    for b in 0..<B {
                        let a = x0 + Int(Float(b) * bw), e = x0 + Int(Float(b + 1) * bw)
                        var sum = 0
                        for x in a..<e { sum += Int(l[row + x]) }
                        cells[y * B + b] = Float(sum) / Float(max(e - a, 1))
                    }
                }
            }
            self.image = img; self.w = w; self.h = h; self.luma = luma; self.cells = cells
        }
    }

    /// Строка совпадает со строкой другого кадра по всем выбранным колонкам (с допуском на сглаживание).
    static let cellTolerance: Float = 6

    static func rowsMatch(_ a: [Float], _ ya: Int, _ b: [Float], _ yb: Int, _ bands: [Int]) -> Bool {
        let B = Frame.bands
        for k in bands where abs(a[ya * B + k] - b[yb * B + k]) > cellTolerance { return false }
        return true
    }

    /// Строка не изменилась на месте (шапка, подвал, пустое место).
    static func rowStill(_ p: Frame, _ c: Frame, _ y: Int, _ bands: [Int]) -> Bool {
        let B = Frame.bands
        for k in bands where abs(p.cells[y * B + k] - c.cells[y * B + k]) > 1.5 { return false }
        return true
    }

    /// Сдвиг содержимого между кадрами: `c[y] = p[y + dy]` (вниз по странице — dy > 0). nil — не понять;
    /// `changed` — кадры заметно различаются (значит, прокрутили, но сдвиг не нашёлся).
    static func match(_ p: Frame, _ c: Frame) -> (dy: Int?, changed: Bool, bands: [Int]) {
        let B = Frame.bands, h = c.h
        // Подвижные колонки: в которых хоть сколько-то строк изменилось. Неподвижные (боковая панель) — вон.
        var bands: [Int] = []
        for k in 0..<B {
            var moved = 0
            for y in 0..<h where abs(p.cells[y * B + k] - c.cells[y * B + k]) > 1.5 { moved += 1 }
            if moved > h / 50 { bands.append(k) }
        }
        guard !bands.isEmpty else { return (nil, false, []) }
        // Неподвижные строки на своих местах в счёт не идут ни с какой стороны.
        var still = [Bool](repeating: false, count: h)
        var changedRows = 0
        for y in 0..<h {
            still[y] = rowStill(p, c, y, bands)
            if !still[y] { changedRows += 1 }
        }
        let changed = changedRows > h / 20
        guard changed else { return (nil, false, bands) }

        // 1) Быстро: профиль строки из 6 групп колонок, каждый сдвиг с шагом в пиксель (строки через одну).
        //    Отбираем несколько лучших кандидатов. 2) Точно: кандидаты сравниваются по всем подвижным колонкам.
        let G = 6
        var groups = [[Int]](repeating: [], count: G)
        for (i, k) in bands.enumerated() { groups[i * G / bands.count].append(k) }
        groups.removeAll { $0.isEmpty }
        let g = groups.count
        var pp = [Float](repeating: 0, count: h * g), cp = [Float](repeating: 0, count: h * g)
        for y in 0..<h {
            for (j, grp) in groups.enumerated() {
                var a: Float = 0, b: Float = 0
                for k in grp { a += p.cells[y * B + k]; b += c.cells[y * B + k] }
                pp[y * g + j] = a / Float(grp.count); cp[y * g + j] = b / Float(grp.count)
            }
        }
        let maxDy = h * 85 / 100
        // Сравнить надо заметную часть изменившегося: иначе далёкий сдвиг с перекрытием в пару строк
        // «совпадает» случайно.
        let minRows = max(changedRows / 4, 16)
        var coarse = [Float](repeating: .infinity, count: 2 * maxDy + 1)
        pp.withUnsafeBufferPointer { P in
            cp.withUnsafeBufferPointer { C in
                for dy in -maxDy...maxDy where dy != 0 {
                    var sum: Float = 0, n = 0
                    var y = max(0, -dy)
                    let end = min(h, h - dy)
                    while y < end {
                        let ya = y + dy
                        if !still[y], !still[ya] {
                            for j in 0..<g { sum += abs(P[ya * g + j] - C[y * g + j]) }
                            n += 1
                        }
                        y += 2
                    }
                    if n >= minRows / 2 { coarse[dy + maxDy] = sum / Float(n * g) }
                }
            }
        }
        // Кандидаты — локальные минимумы, не ближе 3 пикселей друг к другу.
        var cands: [Int] = []
        for i in coarse.indices.sorted(by: { coarse[$0] < coarse[$1] }) where coarse[i].isFinite {
            let dy = i - maxDy
            if cands.allSatisfy({ abs($0 - dy) > 3 }) { cands.append(dy) }
            if cands.count == 6 { break }
        }
        guard !cands.isEmpty else { return (nil, true, bands) }

        // Точная проверка кандидата по всем подвижным колонкам: средняя разница без 25 % худших строк
        // (полупрозрачное поле ввода, мигающий курсор) и доля строк, совпавших строго — ни в одной колонке
        // разница не больше 8 (шум сглаживания проходит, другая цифра в соседней строке — нет).
        let K = Float(bands.count)
        func check(_ dy: Int) -> (cost: Float, strict: Double) {
            var costs: [Float] = []
            var strict = 0
            var y = max(0, -dy)
            let end = min(h, h - dy)
            while y < end {
                let ya = y + dy
                if !still[y], !still[ya] {
                    var sum: Float = 0, worst: Float = 0
                    for k in bands {
                        let d = abs(p.cells[ya * B + k] - c.cells[y * B + k])
                        sum += d
                        if d > worst { worst = d }
                    }
                    costs.append(sum / K)
                    if worst <= 8 { strict += 1 }
                }
                y += 1
            }
            guard costs.count >= minRows else { return (.infinity, 0) }
            costs.sort()
            let keep = max(costs.count * 3 / 4, 1)
            var total: Float = 0
            for i in 0..<keep { total += costs[i] }
            return (total / Float(keep), Double(strict) / Double(costs.count))
        }
        var scored: [(dy: Int, c: Float, strict: Double)] = []
        for d in cands {
            var bestHere = (dy: d, c: Float.infinity, strict: 0.0)
            for dy in (d - 1)...(d + 1) where dy != 0 && abs(dy) <= maxDy {
                let r = check(dy)
                if r.strict > bestHere.strict || (r.strict == bestHere.strict && r.cost < bestHere.c) { bestHere = (dy, r.cost, r.strict) }
            }
            scored.append(bestHere)
        }
        scored.sort { $0.strict != $1.strict ? $0.strict > $1.strict : $0.c < $1.c }
        // Большинство строк совпало строго, похоже в среднем, и заметно лучше следующего кандидата:
        // иначе (периодический текст) легко пришить не ту строку — лучше честно сказать «пропуск».
        guard let win = scored.first, win.strict >= 0.65, win.c <= 3 else { return (nil, true, bands) }
        if scored.count > 1, scored[1].strict > win.strict - 0.25 { return (nil, true, bands) }
        return (win.dy, true, bands)
    }

    /// Прокручиваемые колонки: неподвижная боковая панель у края (с текстом, а не пустое поле) отрезается.
    static func scrollingColumns(_ p: Frame, _ c: Frame, rows: [Bool]) -> Range<Int>? {
        let w = c.w, h = c.h
        var moving = [Bool](repeating: false, count: w)
        var textured = [Bool](repeating: false, count: w)
        p.luma.withUnsafeBufferPointer { pl in
            c.luma.withUnsafeBufferPointer { cl in
                for x in 0..<w {
                    var diff = 0
                    var lo: UInt8 = 255, hi: UInt8 = 0
                    var y = 0
                    while y < h {
                        let a = pl[y * w + x], b = cl[y * w + x]
                        if abs(Int(a) - Int(b)) > 6 { diff += 1 }
                        // Текстура — только по строкам, что прокручиваются (шапка и подвал идут через все колонки).
                        if rows[y] { lo = min(lo, b); hi = max(hi, b) }
                        y += 2
                    }
                    moving[x] = diff > h / 80
                    textured[x] = hi &- lo > 24
                }
            }
        }
        guard let first = moving.firstIndex(of: true), let last = moving.lastIndex(of: true) else { return nil }
        func panel(_ r: Range<Int>) -> Bool {
            r.count >= w * 6 / 100 && r.filter { textured[$0] }.count >= r.count / 10
        }
        let lo = panel(0..<first) ? max(first - 4, 0) : 0
        let hi = panel((last + 1)..<w) ? min(last + 5, w) : w
        return lo == 0 && hi == w ? nil : lo..<hi
    }
}
