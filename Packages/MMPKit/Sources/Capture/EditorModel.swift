import AppKit
import CoreImage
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
        case .red: "Красный"
        case .yellow: "Жёлтый"
        case .green: "Зелёный"
        case .blue: "Синий"
        case .black: "Чёрный"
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
    var title: String { ["Тонко", "Средне", "Толсто"][rawValue - 1] }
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
        case .select: "Выбор"
        case .arrow: "Стрелка"
        case .rect: "Рамка"
        case .text: "Текст"
        case .blur: "Размытие"
        case .step: "Шаг"
        case .marker: "Маркер"
        case .crop: "Обрезка"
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
    let image: CGImage
    /// Пиксели на точку снимка.
    let scale: CGFloat
    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    var annotations: [Annotation] = []
    var draft: Annotation?
    var selected: UUID?
    var tool: Tool = .arrow
    var ink: Ink = .red { didSet { recolorSelected() } }
    var weight: Weight = .regular { didSet { reweightSelected() } }
    var crop: CGRect?
    var cropDraft: CGRect?
    /// Текст, который сейчас набирают.
    var editing: UUID?
    var zoom: CGFloat = 1

    @ObservationIgnored private var undoStack: [([Annotation], CGRect?)] = []
    @ObservationIgnored private var redoStack: [([Annotation], CGRect?)] = []
    @ObservationIgnored private var pixelCache: [CGRect: CGImage] = [:]
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }

    var nextStep: Int {
        (annotations.compactMap { if case let .step(_, n) = $0.kind { n } else { nil } }.max() ?? 0) + 1
    }

    // MARK: Изменения с отменой

    func checkpoint() {
        undoStack.append((annotations, crop))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((annotations, crop))
        (annotations, crop) = last
        selected = nil
        editing = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((annotations, crop))
        (annotations, crop) = next
        selected = nil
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

    private func recolorSelected() {
        guard let id = selected, let i = annotations.firstIndex(where: { $0.id == id }), annotations[i].ink != ink else { return }
        checkpoint()
        annotations[i].ink = ink
    }

    private func reweightSelected() {
        guard let id = selected, let i = annotations.firstIndex(where: { $0.id == id }), annotations[i].weight != weight else { return }
        checkpoint()
        annotations[i].weight = weight
    }

    func hitTest(_ p: CGPoint) -> Annotation? { annotations.last { $0.hit(p) } }

    /// Пикселизация области исходного снимка (для «Размытия»).
    func pixelated(_ r: CGRect) -> CGImage? {
        let key = r.integral
        if let c = pixelCache[key] { return c }
        let px = CGRect(x: key.minX * scale, y: key.minY * scale, width: key.width * scale, height: key.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard px.width >= 2, px.height >= 2, let crop = image.cropping(to: px) else { return nil }
        let ci = CIImage(cgImage: crop)
        let f = CIFilter(name: "CIPixellate")
        f?.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        f?.setValue(max(10 * scale, min(px.width, px.height) / 8), forKey: kCIInputScaleKey)
        f?.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let out = f?.outputImage?.cropped(to: ci.extent),
              let cg = CIContext().createCGImage(out, from: ci.extent) else { return nil }
        if pixelCache.count > 40 { pixelCache.removeAll() }
        pixelCache[key] = cg
        return cg
    }

    // MARK: Готовый снимок

    /// Снимок с пометками (и обрезкой) в исходном разрешении.
    func render() -> CGImage? {
        let view = AnnotatedImage(model: self, editing: false)
            .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = scale
        r.isOpaque = false
        guard let full = r.cgImage else { return nil }
        guard let crop, crop.width >= 2, crop.height >= 2 else { return full }
        return full.cropping(to: CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale).integral) ?? full
    }
}
