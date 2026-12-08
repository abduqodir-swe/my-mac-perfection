import CoreGraphics
import Foundation

/// Сшивка кадров прокрутки.
///
/// Кадр сводится к таблице «строка × 48 колонок» средней яркости. Сдвиг между кадрами ищется нечётко (сглаживание
/// текста при плавной прокрутке не мешает) и только по полосе между шапкой и линией среза: неподвижные шапка
/// и подвал, полупрозрачное поле ввода внизу в поиске не участвуют. Неподвижные колонки (боковая панель внутри
/// области) — тоже. Опорный кадр обновляется при каждом найденном сдвиге: прокрутили вверх и обратно — ничего не
/// повторяется. Если кадр не сходится с опорным, он ищется по всему уже сшитому полотну; разрыв ставится, только
/// когда кадр явно не похож ни на что снятое. Строки полотна хранятся своими копиями (не ссылками на кадры).
nonisolated final class Stitcher: @unchecked Sendable {
    enum LostReason: Equatable { case tooFast, noMatch }

    enum Result: Equatable {
        /// Снимок вырос: сколько строк добавилось и доля сдвига от рабочей полосы (для подсказки «медленнее»).
        case grew(dy: Int, share: Double)
        /// Ничего не сдвинулось (или сдвинулось в пределах уже снятого вниз).
        case same
        /// Прокрутили вверх, в уже снятое: ничего не добавляется.
        case behind
        /// Кадр не сходится ни с опорным, ни с полотном.
        case lost(LostReason)
        /// Возврата не дождались: на месте пропуска — полоса-разрыв, дальше сшивается с текущего кадра.
        case resumed
    }

    static let maxHeight = 40_000
    /// Сколько ждать, прежде чем поставить разрыв: кадр явно не похож на снятое — 1 с, в любом случае — 3 с.
    static let gapAfterClearMiss: TimeInterval = 1.0
    static let gapAfterAnyMiss: TimeInterval = 3.0

    // MARK: Полотно

    /// Строки полотна сверху вниз: свои копии пикселей.
    private(set) var strips: [CGImage] = []
    private(set) var height = 0
    private(set) var width = 0
    /// Таблица яркости для каждой строки полотна (48 на строку; у полосы-разрыва — NaN).
    private var canvasCells: [Float] = []
    /// Прокручиваемые колонки (без неподвижной боковой панели у края), в пикселях. nil — вся ширина.
    private(set) var columns: Range<Int>?
    private(set) var gaps = 0
    var full: Bool { height >= Self.maxHeight }

    // MARK: Зоны кадра

    /// Линия среза: строки берутся до неё. Ниже — подвал и полупрозрачное поле ввода.
    private(set) var cut = 0
    /// Закреплённая шапка: строки сверху, что не едут со страницей.
    private(set) var header = 0
    private var zonesMeasured = false
    private var frame0: Frame?
    private var motionSince: Date?

    // MARK: Слежение

    /// Опорный кадр: последний, чьё место на полотне известно, и строка полотна, на которую ложится его верх.
    private var ref: Frame?
    private var refTop = 0
    /// Кадр, чьи строки дописаны последними: из него берётся низ в конце.
    private var endFrame: Frame?
    /// Последние принятые сдвиги — чтобы отличать верный сдвиг от соседней строки периодического текста.
    private var history: [Int] = []
    /// Шаг автопрокрутки в пикселях (0 — прокручивают руками).
    var autoStep = 0
    private var bands: [Int] = Array(0..<Frame.bands)
    private var columnsFixed = false
    private var lastFastShare: Date?
    /// Когда последний раз кадр сошёлся: недавно сходилось — значит, прокрутили слишком резко, а не «не та область».
    private var lastAccept: Date?

    // MARK: Потеря

    private var pending: Frame?
    private var pendingBestCost: Float = .infinity
    private var lostSince: Date?
    private var misses = 0

    /// Добавить кадр.
    @discardableResult
    func add(_ img: CGImage, now: Date = Date()) -> Result {
        guard let f = Frame(img) else { return .same }
        guard let r = ref, r.w == f.w, r.h == f.h else {
            if ref == nil { start(f); return .grew(dy: 0, share: 0) }
            return .same
        }
        let h = f.h
        // Рабочая полоса: до замера зон — от 12 % до 62 % высоты (полупрозрачная шапка и поле ввода снаружи).
        let band = zonesMeasured ? header..<cut : (h * 12 / 100)..<(h * 62 / 100)
        let m = Self.shift(r, f, band: band, prior: prior, autoStep: autoStep)
        if !m.changed { return pending == nil ? .same : (tick(now: now) ?? .same) }
        if !m.bands.isEmpty { bands = m.bands }
        if let dy = m.dy {
            return accept(f, refTop: refTop + dy, dy: dy, now: now)
        }
        // С опорным не сошлось — ищем кадр по всему полотну (прокрутили обратно в снятое, или чуть обогнали).
        if zonesMeasured, let d = recover(f) {
            return accept(f, refTop: d, dy: d - refTop, now: now)
        }
        return miss(f, now: now)
    }

    /// Проверка разрыва без нового кадра: страница стоит — кадры не идут, а пропуск отметить надо.
    func tick(now: Date = Date()) -> Result? {
        guard let p = pending, let since = lostSince else { return nil }
        let waited = now.timeIntervalSince(since)
        if (waited >= Self.gapAfterClearMiss && misses >= 2 && pendingBestCost >= 8) || waited >= Self.gapAfterAnyMiss {
            gap(p)
            return .resumed
        }
        return nil
    }

    /// Пропуск висит (кадр не нашёлся).
    var isLost: Bool { pending != nil }

    private var prior: Int? {
        guard !history.isEmpty else { return nil }
        let s = history.sorted()
        return s[s.count / 2]
    }

    private func start(_ f: Frame) {
        cut = max(f.h * 62 / 100, 1)
        width = f.w
        frame0 = f
        ref = f
        endFrame = f
        refTop = 0
        appendRows(f, 0..<cut)
    }

    /// Кадр сошёлся: его верх ложится на строку `top` полотна.
    private func accept(_ f: Frame, refTop top: Int, dy: Int, now: Date) -> Result {
        if motionSince == nil { motionSince = now }
        lastAccept = now
        if !columnsFixed, let r = ref {
            columnsFixed = true
            columns = Self.scrollingColumns(r, f, bands: bands)
        }
        if !zonesMeasured {
            measureZones(f, shift: top, now: now)
            if !zonesMeasured {
                // Пока зоны не измерены, ничего не дописываем — только следим за местом.
                pending = nil; lostSince = nil; misses = 0; pendingBestCost = .infinity
                ref = f; refTop = top
                remember(dy)
                return .same
            }
        }
        let start = height - top
        let share = Double(abs(dy)) / Double(max(cut - header, 1))
        if share > 0.4 { lastFastShare = now }
        if start < header {
            // Уехали дальше, чем строк в рабочей полосе: между снятым и кадром дыра. Ждём возврата.
            pending = f
            if lostSince == nil { lostSince = now }
            misses += 1
            pendingBestCost = .infinity
            return .lost(.tooFast)
        }
        pending = nil; lostSince = nil; misses = 0; pendingBestCost = .infinity
        ref = f; refTop = top
        remember(dy)
        if start >= cut { return dy < 0 ? .behind : .same }
        appendRows(f, start..<cut)
        endFrame = f
        return .grew(dy: cut - start, share: share)
    }

    private func remember(_ dy: Int) {
        guard dy > 0 else { return }
        history.append(dy)
        if history.count > 3 { history.removeFirst() }
    }

    private func miss(_ f: Frame, now: Date) -> Result {
        pending = f
        misses += 1
        if lostSince == nil { lostSince = now }
        if let r = tick(now: now) { return r }
        if let t = lastFastShare, now.timeIntervalSince(t) < 0.3 { return .lost(.tooFast) }
        if let t = lastAccept, now.timeIntervalSince(t) < 1.5 { return .lost(.tooFast) }
        // Не сходилось с самого начала или давно — похоже, в области что-то мешает (поле ввода, анимация).
        return motionSince == nil && height <= cut ? .lost(.noMatch) : (lastAccept == nil ? .lost(.noMatch) : .lost(.tooFast))
    }

    /// Разрыв: полоса-разрыв и кадр от шапки до линии среза. Ничего уже снятого не повторяется:
    /// кадр не нашёлся на полотне — значит, его там нет.
    private func gap(_ p: Frame) {
        if !zonesMeasured { zonesMeasured = true }  // без замера — как есть: 62 % и без шапки
        gaps += 1
        if let mark = Self.gapMark(width: width) {
            strips.append(mark)
            height += mark.height
            canvasCells.append(contentsOf: [Float](repeating: .nan, count: mark.height * Frame.bands))
        }
        refTop = height - header
        appendRows(p, header..<cut)
        ref = p
        endFrame = p
        pending = nil; lostSince = nil; misses = 0; pendingBestCost = .infinity
        history.removeAll()
    }

    // MARK: Зоны

    /// Шапка и линия среза по первому кадру и текущему, когда известен накопленный сдвиг `D`:
    /// строки, что съехали ровно на `D`, — страница; что стоят — шапка/подвал; что не сходятся — полупрозрачные.
    private func measureZones(_ f: Frame, shift D: Int, now: Date) {
        guard let f0 = frame0 else { return }
        let h = f.h
        if D >= 24, D <= h * 40 / 100 {
            let B = Frame.bands
            var rigid = [Bool](repeating: false, count: h), overlay = [Bool](repeating: false, count: h)
            var fixed = [Bool](repeating: false, count: h)
            let n = Float(bands.count)
            for y in 0..<(h - D) {
                var res: Float = 0, same: Float = 0, under: Float = 0
                for k in bands {
                    res += abs(f0.cells[(y + D) * B + k] - f.cells[y * B + k])
                    same += abs(f0.cells[y * B + k] - f.cells[y * B + k])
                    under = max(under, abs(f0.cells[(y + D) * B + k] - f0.cells[y * B + k]))
                }
                res /= n; same /= n
                let still = same <= 1.5
                rigid[y] = !still && res <= 3
                overlay[y] = !still && res > 6
                fixed[y] = still && under > 6
            }
            // Низ: снизу вверх до первых 8 подряд «честных» строк страницы — над ними и режем.
            var y = h - D - 1, run = 0, overlayTop = h - D
            while y >= h / 4 {
                if rigid[y] { run += 1; if run >= 8 { overlayTop = y + 8; break } } else { run = 0 }
                y -= 1
            }
            cut = max(min(h * 62 / 100, overlayTop - 16), h / 4)
            // Верх: сверху вниз, пока строки не едут со страницей; шапка — до последней мутной или стоящей
            // над меняющимся. Пустые строки в конце пробега не в счёт.
            var hdr = 0, t = 0
            while t < h / 3, !rigid[t] {
                if overlay[t] || fixed[t] { hdr = t + 1 }
                t += 1
            }
            header = max(min(hdr, cut - 24), 0)
            zonesMeasured = true
        } else if let since = motionSince, now.timeIntervalSince(since) > 1.5 || D > h * 40 / 100 {
            cut = max(h * 62 / 100, 1)
            header = 0
            zonesMeasured = true
        }
        guard zonesMeasured else { return }
        // Первая полоса была до 62 % — подрезаем по новой линии.
        trim(toHeight: cut)
    }

    // MARK: Восстановление по полотну

    /// Где на полотне лежит кадр: ищем его рабочую полосу среди последних трёх экранов полотна.
    private func recover(_ f: Frame) -> Int? {
        let h = f.h, B = Frame.bands
        let textured = (header..<cut).filter { f.textured($0, bands) }
        let minRows = max(textured.count / 3, 16)
        let lo = max(0, height - 3 * h), hi = height - header - minRows
        guard hi > lo, textured.count >= 16 else { pendingBestCost = .infinity; return nil }
        func check(_ d: Int, step: Int) -> (cost: Float, strict: Double) {
            var costs: [Float] = [], strict = 0
            var i = 0
            while i < textured.count {
                let y = textured[i]
                let cy = d + y
                if cy >= 0, cy < height {
                    let base = cy * B
                    if !canvasCells[base].isNaN {
                        var sum: Float = 0, worst: Float = 0
                        for k in bands {
                            let diff = abs(canvasCells[base + k] - f.cells[y * B + k])
                            sum += diff; if diff > worst { worst = diff }
                        }
                        costs.append(sum / Float(bands.count))
                        if worst <= 8 { strict += 1 }
                    }
                }
                i += step
            }
            guard costs.count * step >= minRows else { return (.infinity, 0) }
            costs.sort()
            let keep = max(costs.count * 3 / 4, 1)
            return (costs[0..<keep].reduce(0, +) / Float(keep), Double(strict) / Double(costs.count))
        }
        var coarse: [(d: Int, c: Float)] = []
        var d = lo
        while d <= hi { let c = check(d, step: 3).cost; if c.isFinite { coarse.append((d, c)) }; d += 2 }
        coarse.sort { $0.c < $1.c }
        var scored: [(d: Int, c: Float, strict: Double)] = []
        for cd in coarse.map(\.d) where scored.allSatisfy({ abs($0.d - cd) > 4 }) {
            var bestHere = (d: cd, c: Float.infinity, strict: 0.0)
            for dd in (cd - 1)...(cd + 1) {
                let r = check(dd, step: 1)
                if r.strict > bestHere.strict || (r.strict == bestHere.strict && r.cost < bestHere.c) { bestHere = (dd, r.cost, r.strict) }
            }
            scored.append(bestHere)
            if scored.count >= 6 { break }
        }
        scored.sort { $0.strict != $1.strict ? $0.strict > $1.strict : $0.c < $1.c }
        pendingBestCost = scored.first?.c ?? .infinity
        guard let win = scored.first, win.strict >= 0.65, win.c <= 3,
              scored.count < 2 || scored[1].strict <= win.strict - 0.25 else { return nil }
        return win.d
    }

    // MARK: Строки полотна

    private func appendRows(_ f: Frame, _ rows: Range<Int>) {
        guard !rows.isEmpty, let strip = Self.ownedRows(f.image, rows) else { return }
        strips.append(strip)
        height += rows.count
        let B = Frame.bands
        canvasCells.append(contentsOf: f.cells[(rows.lowerBound * B)..<(rows.upperBound * B)])
    }

    /// Срезать полотно до высоты `n` (первая полоса после замера зон).
    private func trim(toHeight n: Int) {
        while height > n, let last = strips.last {
            let extra = height - n
            if last.height <= extra {
                strips.removeLast(); height -= last.height
            } else if let part = Self.ownedRows(last, 0..<(last.height - extra)) {
                strips[strips.count - 1] = part; height -= extra
            } else { break }
        }
        canvasCells.removeLast(max(canvasCells.count - height * Frame.bands, 0))
    }

    /// Строки картинки — своей копией пикселей (обрезка через cropping держала бы весь кадр в памяти).
    static func ownedRows(_ img: CGImage, _ rows: Range<Int>) -> CGImage? {
        let w = img.width, n = rows.count
        guard n > 0, let ctx = CGContext(data: nil, width: w, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Картинка рисуется снизу вверх: сдвигаем её так, чтобы строки rows попали в контекст высотой n.
        ctx.draw(img, in: CGRect(x: 0, y: CGFloat(n + rows.lowerBound - img.height), width: CGFloat(w), height: CGFloat(img.height)))
        return ctx.makeImage()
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

    /// Готовый снимок: полотно и низ последнего дописанного кадра от линии среза (подвал, поле ввода — один раз).
    /// Висящий пропуск дописывается разрывом. Неподвижная боковая панель у края отрезается.
    func compose() -> CGImage? {
        if let p = pending { gap(p) }
        guard width > 0 else { return nil }
        var parts = strips
        if let e = endFrame, e.h > cut, let tail = Self.ownedRows(e.image, cut..<e.h) {
            parts.append(tail)
        }
        let total = parts.reduce(0) { $0 + $1.height }
        let cols = columns ?? 0..<width
        guard total > 0, let ctx = CGContext(data: nil, width: cols.count, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var y = total
        for p in parts {
            y -= p.height
            ctx.draw(p, in: CGRect(x: -cols.lowerBound, y: y, width: p.width, height: p.height))
        }
        return ctx.makeImage()
    }

    /// Превью для панели: нижние ~2 экрана полотна, ширина `w` пикселей.
    func preview(width w: Int) -> CGImage? {
        guard width > 0, let ref else { return nil }
        let cols = columns ?? 0..<width
        let s = CGFloat(w) / CGFloat(cols.count)
        var picked: [CGImage] = [], rows = 0
        for p in strips.reversed() {
            picked.append(p); rows += p.height
            if rows >= ref.h * 2 { break }
        }
        let total = max(Int(CGFloat(rows) * s), 1)
        guard let ctx = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        var y: CGFloat = 0
        for p in picked {
            let ph = CGFloat(p.height) * s
            ctx.draw(p, in: CGRect(x: -CGFloat(cols.lowerBound) * s, y: y - 0.5, width: CGFloat(p.width) * s, height: ph + 1))
            y += ph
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
            guard w >= Frame.bands, h > 32 else { return nil }
            var luma = [UInt8](repeating: 0, count: w * h)
            let ok = luma.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            let B = Frame.bands
            // Колонки не выходят за край строки: при ширине ровно 48 последняя читала пиксель следующей строки.
            let x0 = min(w * 3 / 100, w - B), x1 = min(max(w - w * 3 / 100, x0 + B), w)
            let bw = Float(x1 - x0) / Float(B)
            var cells = [Float](repeating: 0, count: h * B)
            luma.withUnsafeBufferPointer { l in
                cells.withUnsafeMutableBufferPointer { c in
                    for y in 0..<h {
                        let row = y * w
                        for b in 0..<B {
                            let a = x0 + Int(Float(b) * bw), e = x0 + Int(Float(b + 1) * bw)
                            var sum = 0
                            for x in a..<e { sum += Int(l[row + x]) }
                            c[y * B + b] = Float(sum) / Float(max(e - a, 1))
                        }
                    }
                }
            }
            self.image = img; self.w = w; self.h = h; self.luma = luma; self.cells = cells
        }

        /// В строке есть рисунок (не пустая полоса фона).
        func textured(_ y: Int, _ bands: [Int]) -> Bool {
            var lo: Float = 255, hi: Float = 0
            for k in bands { let v = cells[y * Frame.bands + k]; lo = min(lo, v); hi = max(hi, v) }
            return hi - lo > 6
        }
    }

    /// Строка не изменилась на месте (шапка, подвал, пустое место).
    static func rowStill(_ p: Frame, _ c: Frame, _ y: Int, _ bands: [Int]) -> Bool {
        let B = Frame.bands
        for k in bands where abs(p.cells[y * B + k] - c.cells[y * B + k]) > 1.5 { return false }
        return true
    }

    /// Сдвиг содержимого между кадрами по рабочей полосе: `c[y] = p[y + dy]` (вниз по странице — dy > 0).
    /// Сравниваются только строки полосы на обеих позициях. `changed` — полоса заметно изменилась.
    static func shift(_ p: Frame, _ c: Frame, band: Range<Int>, prior: Int?, autoStep: Int)
        -> (dy: Int?, changed: Bool, bands: [Int]) {
        let B = Frame.bands, h = c.h
        // Подвижные колонки: в которых хоть сколько-то строк полосы изменилось. Неподвижные (панель) — вон.
        var bands: [Int] = []
        for k in 0..<B {
            var moved = 0
            for y in band where abs(p.cells[y * B + k] - c.cells[y * B + k]) > 1.5 { moved += 1 }
            if moved > band.count / 50 { bands.append(k) }
        }
        guard !bands.isEmpty else { return (nil, false, []) }
        var still = [Bool](repeating: true, count: h)
        var changedRows = 0
        for y in band {
            still[y] = rowStill(p, c, y, bands)
            if !still[y] { changedRows += 1 }
        }
        guard changedRows > band.count / 20 else { return (nil, false, bands) }
        let minRows = max(changedRows / 4, 24)
        let maxDy = band.count - minRows
        guard maxDy > 0 else { return (nil, true, bands) }

        // 1) Быстро: профиль строки из 6 групп колонок, каждый сдвиг с шагом в пиксель (строки через одну).
        let G = 6
        var groups = [[Int]](repeating: [], count: G)
        for (i, k) in bands.enumerated() { groups[i * G / bands.count].append(k) }
        groups.removeAll { $0.isEmpty }
        let g = groups.count
        var pp = [Float](repeating: 0, count: h * g), cp = [Float](repeating: 0, count: h * g)
        for y in band {
            for (j, grp) in groups.enumerated() {
                var a: Float = 0, b: Float = 0
                for k in grp { a += p.cells[y * B + k]; b += c.cells[y * B + k] }
                pp[y * g + j] = a / Float(grp.count); cp[y * g + j] = b / Float(grp.count)
            }
        }
        var coarse = [Float](repeating: .infinity, count: 2 * maxDy + 1)
        pp.withUnsafeBufferPointer { P in
            cp.withUnsafeBufferPointer { C in
                for dy in -maxDy...maxDy where dy != 0 {
                    var sum: Float = 0, n = 0
                    var y = max(band.lowerBound, band.lowerBound - dy)
                    let end = min(band.upperBound, band.upperBound - dy)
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
        var cands: [Int] = []
        for i in coarse.indices.sorted(by: { coarse[$0] < coarse[$1] }) where coarse[i].isFinite {
            let dy = i - maxDy
            if cands.allSatisfy({ abs($0 - dy) > 3 }) { cands.append(dy) }
            if cands.count == 6 { break }
        }
        // Ожидаемый сдвиг (по прошлым или шагу автопрокрутки) — всегда среди кандидатов.
        let v = prior ?? (autoStep > 0 ? autoStep : nil)
        if let v, abs(v) <= maxDy, cands.allSatisfy({ abs($0 - v) > 3 }) { cands.append(v) }
        guard !cands.isEmpty else { return (nil, true, bands) }

        // 2) Точно: все подвижные колонки, средняя разница без 25 % худших строк и доля строк, совпавших строго
        //    (ни в одной колонке разница не больше 8: шум сглаживания проходит, другая цифра — нет).
        let K = Float(bands.count)
        func check(_ dy: Int) -> (cost: Float, strict: Double) {
            var costs: [Float] = []
            var strict = 0
            var y = max(band.lowerBound, band.lowerBound - dy)
            let end = min(band.upperBound, band.upperBound - dy)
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
        // Правило А: большинство строк совпало строго, похоже в среднем, и заметно лучше следующего кандидата.
        if let win = scored.first, win.strict >= 0.65, win.c <= 3,
           scored.count < 2 || scored[1].strict <= win.strict - 0.25 {
            return (win.dy, true, bands)
        }
        // Правило Б: рядом с ожидаемым сдвигом. Соседняя строка периодического текста лежит на целую строку
        // дальше от ожидаемого — так неоднозначность снимается.
        if let v {
            let w = max(10, abs(v) / 2)
            let near = scored.filter { abs($0.dy - v) <= w }.sorted { $0.strict > $1.strict }
            if let pick = near.first, pick.strict >= 0.5, pick.c <= 4,
               !scored.contains(where: { $0.dy != pick.dy && abs($0.dy - v) <= 2 * w && $0.strict > pick.strict - 0.1 }) {
                return (pick.dy, true, bands)
            }
        }
        return (nil, true, bands)
    }

    /// Прокручиваемые колонки: неподвижная боковая панель у края (с текстом, а не пустое поле) отрезается.
    static func scrollingColumns(_ p: Frame, _ c: Frame, bands: [Int]) -> Range<Int>? {
        let w = c.w, h = c.h
        let rows = (0..<h).map { !rowStill(p, c, $0, bands) }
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
