import AppKit
import SwiftUI

/// Цвет пометки. Линии — `line`, плашки с белым текстом и номера шагов — `plaque` (темнее, чтобы белый читался).
enum Ink: String, CaseIterable, Identifiable {
    case red, yellow, green, blue, black
    var id: String { rawValue }

    var line: Color {
        switch self {
        case .red: Color(hex: 0xFF5A4F)
        case .yellow: Color(hex: 0xFFD60A)
        case .green: Color(hex: 0x32D74B)
        case .blue: Color(hex: 0x0A84FF)
        case .black: Color(hex: 0x1C1C1E)
        }
    }

    var plaque: Color {
        switch self {
        case .red: Color(hex: 0xD93328)
        case .yellow: Color(hex: 0xB38600)
        case .green: Color(hex: 0x1E8E3E)
        case .blue: Color(hex: 0x0062CC)
        case .black: Color(hex: 0x1C1C1E)
        }
    }

    var title: String {
        switch self {
        case .red: String(localized: "Красный")
        case .yellow: String(localized: "Жёлтый")
        case .green: String(localized: "Зелёный")
        case .blue: String(localized: "Синий")
        case .black: String(localized: "Чёрный")
        }
    }
}

/// Толщина: тонко, средне, толсто.
enum Weight: Int, CaseIterable, Identifiable {
    case thin = 1, regular, thick
    var id: Int { rawValue }
    var line: CGFloat { [3, 5, 8][rawValue - 1] }
    var font: CGFloat { [14, 18, 26][rawValue - 1] }
    var step: CGFloat { [22, 28, 38][rawValue - 1] }
    var title: String { [String(localized: "Тонко"), String(localized: "Средне"), String(localized: "Толсто")][rawValue - 1] }
}

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rect, text, blur, step, marker, crop
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rect: "rectangle"
        case .text: "textformat"
        case .blur: "aqi.medium"
        case .step: "1.circle"
        case .marker: "highlighter"
        case .crop: "crop"
        }
    }

    var title: String {
        switch self {
        case .select: String(localized: "Выбор")
        case .arrow: String(localized: "Стрелка")
        case .rect: String(localized: "Рамка")
        case .text: String(localized: "Текст")
        case .blur: String(localized: "Размытие")
        case .step: String(localized: "Шаг")
        case .marker: String(localized: "Маркер")
        case .crop: String(localized: "Обрезка")
        }
    }

    /// Клавиша инструмента.
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rect: "r"
        case .text: "t"
        case .blur: "b"
        case .step: "n"
        case .marker: "m"
        case .crop: "c"
        }
    }

    /// Та же клавиша по коду (ANSI) — когда раскладка не латинская и буква приходит русской.
    var keyCode: UInt16 {
        switch self {
        case .select: 9
        case .arrow: 0
        case .rect: 15
        case .text: 17
        case .blur: 11
        case .step: 45
        case .marker: 46
        case .crop: 8
        }
    }
}

/// Пометка поверх снимка. Координаты — в точках снимка (не окна).
struct Annotation: Identifiable, Equatable {
    enum Kind: Equatable {
        case arrow(CGPoint, CGPoint)
        case rect(CGRect)
        case text(CGPoint, String)
        case blur(CGRect)
        case step(CGPoint, Int)
        case marker([CGPoint])
    }

    var id = UUID()
    var kind: Kind
    var ink: Ink
    var weight: Weight

    func moved(by d: CGSize) -> Annotation {
        var a = self
        let m = { (p: CGPoint) in CGPoint(x: p.x + d.width, y: p.y + d.height) }
        switch kind {
        case let .arrow(s, e): a.kind = .arrow(m(s), m(e))
        case let .rect(r): a.kind = .rect(r.offsetBy(dx: d.width, dy: d.height))
        case let .text(p, t): a.kind = .text(m(p), t)
        case let .blur(r): a.kind = .blur(r.offsetBy(dx: d.width, dy: d.height))
        case let .step(p, n): a.kind = .step(m(p), n)
        case let .marker(ps): a.kind = .marker(ps.map(m))
        }
        return a
    }

    /// Рамка пометки — для выделения и попадания.
    var bounds: CGRect {
        switch kind {
        case let .arrow(s, e): return CGRect(x: min(s.x, e.x), y: min(s.y, e.y), width: abs(e.x - s.x), height: abs(e.y - s.y))
        case let .rect(r), let .blur(r): return r
        case let .text(p, t):
            let size = TextPlaque.size(t, font: weight.font)
            return CGRect(origin: p, size: size)
        case let .step(p, _): return CGRect(x: p.x - weight.step / 2, y: p.y - weight.step / 2, width: weight.step, height: weight.step)
        case let .marker(ps):
            guard let f = ps.first else { return .zero }
            return ps.reduce(CGRect(origin: f, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
    }

    /// Надпись без текста: не рисуется в готовом снимке и не ловит щелчки.
    var isBlankText: Bool {
        guard case let .text(_, t) = kind else { return false }
        return t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func hit(_ p: CGPoint) -> Bool {
        let slop = max(weight.line, 4) + 6
        switch kind {
        case let .arrow(s, e): return Self.distance(p, s, e) <= slop
        case let .rect(r):
            return r.insetBy(dx: -slop, dy: -slop).contains(p) && !r.insetBy(dx: slop, dy: slop).contains(p)
        case let .marker(ps): return zip(ps, ps.dropFirst()).contains { Self.distance(p, $0, $1) <= 14 }
        default: return bounds.insetBy(dx: -4, dy: -4).contains(p)
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

enum TextPlaque {
    static func size(_ text: String, font: CGFloat) -> CGSize {
        let f = NSFont.systemFont(ofSize: font, weight: .semibold)
        let lines = (text.isEmpty ? " " : text).split(separator: "\n", omittingEmptySubsequences: false)
        let w = lines.map { (String($0) as NSString).size(withAttributes: [.font: f]).width }.max() ?? 0
        return CGSize(width: ceil(w) + font * 0.9, height: ceil(f.boundingRectForFont.height * 0.92) * CGFloat(lines.count) + font * 0.5)
    }
}

/// Редактор: исходный снимок не меняется, пометки — отдельным списком, их можно двигать и удалять до сохранения.
@Observable final class EditorModel {
    nonisolated deinit {}
    let image: CGImage
    /// Пиксели на точку снимка.
    let scale: CGFloat
    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    var annotations: [Annotation] = []
    var draft: Annotation?
    var selected: UUID?
    /// Смена инструмента заканчивает набор надписи и снимает выбор — иначе цвет для следующей стрелки
    /// перекрасил бы старую пометку, а Delete удалил бы её.
    var tool: Tool = .arrow {
        didSet {
            guard tool != oldValue else { return }
            finishEditing()
            selected = nil
            draft = nil
            cropDraft = nil
        }
    }
    var ink: Ink = .red { didSet { recolorSelected() } }
    var weight: Weight = .regular { didSet { reweightSelected() } }
    var crop: CGRect?
    var cropDraft: CGRect?
    /// Надпись, которую сейчас набирают. Меняется только через addText / beginEditing / finishEditing.
    private(set) var editing: UUID?
    var zoom: CGFloat = 1
    /// Снимок намного выше окна (склейка прокруткой): холст листается по ширине, а не сжимается в полоску.
    var tall = false
    /// Высокий снимок — целиком в окне (для обрезки). Переключается щелчком по «%».
    var fitAll = false

    private struct Snapshot: Equatable {
        var annotations: [Annotation]
        var crop: CGRect?
    }

    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    /// Набираемая надпись новая: шаг отмены уже сделал add().
    @ObservationIgnored private var editIsNew = false
    /// Шаг отмены для этой правки надписи уже сделан (у старой надписи — при первой настоящей правке).
    @ObservationIgnored private var editCheckpointed = false
    /// Что ушло наружу последним (копия, файл, закреп) — чтобы при закрытии не спрашивать зря.
    @ObservationIgnored private var exportedState = Snapshot(annotations: [], crop: nil)
    /// Хоть что-то ушло наружу за жизнь окна.
    @ObservationIgnored private(set) var everExported = false
    @ObservationIgnored private var mosaicImage: CGImage?
    @ObservationIgnored private var mosaicReady = false
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }

    var nextStep: Int {
        (annotations.compactMap { if case let .step(_, n) = $0.kind { n } else { nil } }.max() ?? 0) + 1
    }

    private var current: Snapshot { Snapshot(annotations: annotations, crop: crop) }

    // MARK: Изменения с отменой

    func checkpoint() {
        undoStack.append(current)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(current)
        (annotations, crop) = (last.annotations, last.crop)
        selected = nil
        dropEditing()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current)
        (annotations, crop) = (next.annotations, next.crop)
        selected = nil
        dropEditing()
    }

    func add(_ a: Annotation) {
        checkpoint()
        annotations.append(a)
    }

    func replace(_ a: Annotation) {
        guard let i = annotations.firstIndex(where: { $0.id == a.id }) else { return }
        annotations[i] = a
    }

    func deleteSelected() {
        guard let id = selected else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
        selected = nil
    }

    /// Выбор пометки инструментом «Выбор»: её цвет и толщина переходят в панель
    /// (перекраска при равных значениях ничего не делает).
    func select(_ a: Annotation) {
        selected = a.id
        ink = a.ink
        weight = a.weight
    }

    /// Esc посреди рисования: бросить черновик. false — бросать нечего.
    func cancelDraft() -> Bool {
        guard draft != nil || cropDraft != nil else { return false }
        draft = nil
        cropDraft = nil
        return true
    }

    /// Цвет и толщина меняют набираемую надпись, а в режиме «Выбор» — выбранную пометку.
    private var styleTarget: Int? {
        guard let id = editing ?? (tool == .select ? selected : nil) else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    private func styleCheckpoint(_ i: Int) {
        if annotations[i].id == editing { touchEditing() } else { checkpoint() }
    }

    private func recolorSelected() {
        guard let i = styleTarget, annotations[i].ink != ink else { return }
        styleCheckpoint(i)
        annotations[i].ink = ink
    }

    private func reweightSelected() {
        guard let i = styleTarget, annotations[i].weight != weight else { return }
        styleCheckpoint(i)
        annotations[i].weight = weight
    }

    func hitTest(_ p: CGPoint) -> Annotation? { annotations.last { !$0.isBlankText && $0.hit(p) } }

    // MARK: Надписи

    /// Новая надпись (p — левый верх плашки), сразу в наборе.
    func addText(at p: CGPoint) {
        finishEditing()
        let a = Annotation(kind: .text(p, ""), ink: ink, weight: weight)
        add(a)
        editing = a.id
        editIsNew = true
        editCheckpointed = true
    }

    /// Править готовую надпись. Её цвет и толщина переходят в панель.
    func beginEditing(_ a: Annotation) {
        guard case .text = a.kind, editing != a.id else { return }
        finishEditing()
        editing = a.id
        editIsNew = false
        editCheckpointed = false
        ink = a.ink
        weight = a.weight
    }

    /// Набор текста. Шаг отмены — при первой настоящей правке, один на весь набор.
    func editText(_ text: String) {
        guard let id = editing, let i = annotations.firstIndex(where: { $0.id == id }),
              case let .text(p, old) = annotations[i].kind, old != text else { return }
        touchEditing()
        annotations[i].kind = .text(p, text)
    }

    /// Закончить набор. Пустая надпись удаляется, а у только что добавленной уходит и её пустой шаг отмены.
    func finishEditing() {
        guard let id = editing else { return }
        let isNew = editIsNew
        dropEditing()
        if tool != .select { selected = nil }
        guard let i = annotations.firstIndex(where: { $0.id == id }), annotations[i].isBlankText else { return }
        annotations.remove(at: i)
        if isNew, undoStack.last == current { undoStack.removeLast() }
    }

    private func dropEditing() {
        editing = nil
        editIsNew = false
        editCheckpointed = false
    }

    private func touchEditing() {
        guard !editCheckpointed else { return }
        checkpoint()
        editCheckpointed = true
    }

    // MARK: Ушло ли наружу

    /// Есть правки, которые никуда не ушли: не скопированы, не сохранены, не закреплены.
    var hasUnexportedChanges: Bool { visible != exportedState }

    func markExported() {
        exportedState = visible
        everExported = true
    }

    /// Состояние без пустых надписей — их в готовом снимке нет.
    private var visible: Snapshot {
        var s = current
        s.annotations.removeAll { $0.isBlankText }
        return s
    }

    // MARK: Размытие

    /// Пикселизация всего снимка: строится один раз, по пикселю на блок. «Размытие» растягивает её
    /// без сглаживания и рисует только внутри своей рамки — ни контекстов, ни кэша на каждую рамку.
    var mosaic: CGImage? {
        if !mosaicReady {
            mosaicReady = true
            mosaicImage = makeMosaic()
        }
        return mosaicImage
    }

    private func makeMosaic() -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let block = max(10 * scale, min(w, h) / 120)
        let cols = max(1, Int((w / block).rounded())), rows = max(1, Int((h / block).rounded()))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let ctx = own.flatMap({ CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: info) })
                ?? CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
        else { return nil }
        // Сжатие с высоким качеством усредняет каждый блок.
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        return ctx.makeImage()
    }

    // MARK: Готовый снимок

    /// Снимок с пометками (и обрезкой) в исходном разрешении.
    func render() -> CGImage? {
        var px: CGRect?
        if let crop, crop.width >= 2, crop.height >= 2 {
            px = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale).integral
        }
        // Пометок нет — перерисовывать нечего: исходник или его вырез, без отрисовки на главном потоке.
        if draft == nil, !annotations.contains(where: { !$0.isBlankText }) {
            guard let px else { return image }
            return image.cropping(to: px) ?? image
        }
        let view = AnnotatedImage(model: self, editing: false)
            .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = scale
        r.isOpaque = false
        guard let full = r.cgImage else { return nil }
        guard let px else { return full }
        return full.cropping(to: px) ?? full
    }
}
