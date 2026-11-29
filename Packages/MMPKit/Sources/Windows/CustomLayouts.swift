import AppKit
import Core
import SwiftUI

/// Своя зона: сетка строки × столбцы и выделенный прямоугольник ячеек.
struct CustomZone: Codable, Hashable, Identifiable {
    var id = UUID()
    var rows: Int
    var cols: Int
    /// Выделение: столбцы c0...c1, строки r0...r1 (включительно, с нуля).
    var c0: Int, r0: Int, c1: Int, r1: Int

    /// Доля экрана: 0...1, начало сверху слева.
    var unit: CGRect {
        CGRect(x: CGFloat(c0) / CGFloat(cols), y: CGFloat(r0) / CGFloat(rows),
               width: CGFloat(c1 - c0 + 1) / CGFloat(cols), height: CGFloat(r1 - r0 + 1) / CGFloat(rows))
    }

    var title: String {
        let cs = c0 == c1 ? String(localized: "столбец \(c0 + 1)") : String(localized: "столбцы \(c0 + 1)–\(c1 + 1)")
        let rs = r0 == r1 ? String(localized: "строка \(r0 + 1)") : String(localized: "строки \(r0 + 1)–\(r1 + 1)")
        if r0 == 0, r1 == rows - 1 { return String(localized: "Сетка \(cols)×\(rows): \(cs)") }
        if c0 == 0, c1 == cols - 1 { return String(localized: "Сетка \(cols)×\(rows): \(rs)") }
        return String(localized: "Сетка \(cols)×\(rows): \(cs), \(rs)")
    }
}

/// Свои зоны хранятся в UserDefaults списком.
enum CustomZones {
    static let key = ModuleDefaults(moduleID: "windows").key("customZones")

    static var all: [CustomZone] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let z = try? JSONDecoder().decode([CustomZone].self, from: d) else { return [] }
            return z
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

/// Куда ставить окно с карты: готовая раскладка или своя зона.
enum LayoutTarget: Hashable, Identifiable {
    case preset(WindowLayout)
    case custom(CustomZone)

    var id: String {
        switch self {
        case .preset(let l): l.rawValue
        case .custom(let z): z.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .preset(let l): l.title
        case .custom(let z): z.title
        }
    }

    /// Доля экрана — для значка на плитке.
    var unit: CGRect {
        switch self {
        case .preset(.center): CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        case .preset(let l): l.rect(in: CGRect(x: 0, y: 0, width: 1, height: 1), current: .zero)
        case .custom(let z): z.unit
        }
    }

    /// Рамка в видимой области `v` (координаты AX).
    func rect(in v: CGRect, current: CGRect) -> CGRect {
        switch self {
        case .preset(let l): return l.rect(in: v, current: current).integral
        case .custom(let z):
            let u = z.unit
            return CGRect(x: v.minX + u.minX * v.width, y: v.minY + u.minY * v.height,
                          width: u.width * v.width, height: u.height * v.height).integral
        }
    }
}

// MARK: - Редактор своей сетки

/// Сетка строки × столбцы: тянешь мышью по ячейкам — выделяется прямоугольник будущей зоны.
struct GridEditor: View {
    let onSave: (CustomZone) -> Void
    let onCancel: () -> Void
    @State private var rows = 2
    @State private var cols = 3
    @State private var start: (c: Int, r: Int)?
    @State private var end: (c: Int, r: Int)?

    private var selection: (c0: Int, r0: Int, c1: Int, r1: Int)? {
        guard let start, let end else { return nil }
        return (min(start.c, end.c), min(start.r, end.r), max(start.c, end.c), max(start.r, end.r))
    }

    var body: some View {
        let tint = ModuleColor.windows.color
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.l) {
                Stepper("Столбцы: \(cols)", value: $cols, in: 1...8).onChange(of: cols) { _, _ in clear() }
                Stepper("Строки: \(rows)", value: $rows, in: 1...6).onChange(of: rows) { _, _ in clear() }
            }
            .font(Typo.body)
            GeometryReader { g in
                let cw = g.size.width / CGFloat(cols), rh = g.size.height / CGFloat(rows)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.fill)
                    ForEach(0..<rows, id: \.self) { r in
                        ForEach(0..<cols, id: \.self) { c in
                            let on = selection.map { c >= $0.c0 && c <= $0.c1 && r >= $0.r0 && r <= $0.r1 } ?? false
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(on ? tint.opacity(0.55) : Palette.fillStrong)
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(on ? tint : .clear, lineWidth: 1.5))
                                .frame(width: cw - 6, height: rh - 6)
                                .offset(x: CGFloat(c) * cw + 3, y: CGFloat(r) * rh + 3)
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let cell = { (p: CGPoint) in (c: min(max(Int(p.x / cw), 0), cols - 1), r: min(max(Int(p.y / rh), 0), rows - 1)) }
                    if start == nil || v.translation == .zero { start = cell(v.startLocation) }
                    end = cell(v.location)
                })
                .animation(Springs.control, value: selection.map { "\($0)" })
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .frame(maxWidth: 360)
            HStack(spacing: Spacing.s) {
                Button("Сохранить зону") {
                    guard let s = selection else { return }
                    onSave(CustomZone(rows: rows, cols: cols, c0: s.c0, r0: s.r0, c1: s.c1, r1: s.r1))
                    clear()
                }
                .buttonStyle(.primary)
                .disabled(selection == nil)
                Button("Отмена", action: onCancel).buttonStyle(.secondary)
            }
        }
    }

    private func clear() { start = nil; end = nil }
}

/// Значок зоны: экран с закрашенной долей.
struct ZoneGlyph: View {
    let unit: CGRect
    var active = false
    var tint: Color = ModuleColor.windows.color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Palette.textPrimary.opacity(active ? 0.75 : 0.32), lineWidth: 1)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(active ? tint : Palette.textPrimary.opacity(0.55))
                    .frame(width: max(unit.width * (w - 4), 2), height: max(unit.height * (h - 4), 2))
                    .offset(x: 2 + unit.minX * (w - 4), y: 2 + unit.minY * (h - 4))
            }
        }
    }
}
