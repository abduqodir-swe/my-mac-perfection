import AppKit
import Core
import CoreImage.CIFilterBuiltins
import CoreServices
import SwiftUI

/// Инструменты Дока: конвертер, QR-код, текст, словарь.
enum ToolWidgets {
    static let ids = ["dock.convert", "dock.qr", "dock.text", "dock.dict"]

    static let converter = Converter()
    static let qr = QRState()
    static let text = TextState()
    static let dict = DictState()

    static func register() {
        let x = DockExtras.shared
        x.add(.init(id: "dock.convert", title: String(localized: "Конвертер"), symbol: "arrow.left.arrow.right", tint: .teal, group: .tools,
                    cardSize: CGSize(width: 300, height: 168),
                    face: {
                        .init(symbol: "arrow.left.arrow.right", tint: .teal, value: String(localized: "Конвертер"),
                              label: String(localized: "Длина, вес…"))
                    },
                    card: { AnyView(ConverterCard(c: converter)) }))
        x.add(.init(id: "dock.qr", title: String(localized: "QR-код"), symbol: "qrcode", tint: .indigo, group: .tools,
                    cardSize: CGSize(width: 280, height: 300),
                    face: {
                        .init(symbol: "qrcode", tint: .indigo, value: String(localized: "QR-код"), label: String(localized: "Текст или ссылка"))
                    },
                    card: {
                        qr.prefillFromClipboard()
                        return AnyView(QRCard(s: qr))
                    }))
        x.add(.init(id: "dock.text", title: String(localized: "Текст"), symbol: "textformat", tint: .mint, group: .tools,
                    cardSize: CGSize(width: 340, height: 290),
                    face: {
                        .init(symbol: "textformat", tint: .mint, value: String(localized: "Текст"), label: String(localized: "Преобразовать"))
                    },
                    card: {
                        text.prefillFromClipboard()
                        return AnyView(TextCard(s: text))
                    }))
        x.add(.init(id: "dock.dict", title: String(localized: "Словарь"), symbol: "character.book.closed.fill", tint: .brown, group: .tools,
                    cardSize: CGSize(width: 320, height: 260),
                    face: {
                        .init(symbol: "character.book.closed.fill", tint: .brown,
                              value: dict.word.isEmpty ? String(localized: "Словарь") : dict.word,
                              label: String(localized: "Найти слово"))
                    },
                    card: { AnyView(DictCard(s: dict)) }))
    }

    static func unregister() { for id in ids { DockExtras.shared.remove(id) } }

    /// Строка из буфера обмена, если она короткая и текстовая.
    static var clipboardText: String? {
        guard let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s.count < 4000 else { return nil }
        return s
    }
}

// MARK: Конвертер

@Observable final class Converter {
    nonisolated deinit {}
    enum Kind: String, CaseIterable, Identifiable {
        case length, mass, temperature, volume, speed, area, data, time
        var id: String { rawValue }
        var title: String {
            switch self {
            case .length: String(localized: "Длина")
            case .mass: String(localized: "Вес")
            case .temperature: String(localized: "Температура")
            case .volume: String(localized: "Объём")
            case .speed: String(localized: "Скорость")
            case .area: String(localized: "Площадь")
            case .data: String(localized: "Данные")
            case .time: String(localized: "Время")
            }
        }
        var units: [Dimension] {
            switch self {
            case .length: [UnitLength.millimeters, UnitLength.centimeters, UnitLength.meters, UnitLength.kilometers, UnitLength.inches, UnitLength.feet, UnitLength.yards, UnitLength.miles]
            case .mass: [UnitMass.grams, UnitMass.kilograms, UnitMass.metricTons, UnitMass.ounces, UnitMass.pounds]
            case .temperature: [UnitTemperature.celsius, UnitTemperature.fahrenheit, UnitTemperature.kelvin]
            case .volume: [UnitVolume.milliliters, UnitVolume.liters, UnitVolume.cubicMeters, UnitVolume.teaspoons, UnitVolume.tablespoons, UnitVolume.cups, UnitVolume.fluidOunces, UnitVolume.gallons]
            case .speed: [UnitSpeed.metersPerSecond, UnitSpeed.kilometersPerHour, UnitSpeed.milesPerHour, UnitSpeed.knots]
            case .area: [UnitArea.squareCentimeters, UnitArea.squareMeters, UnitArea.hectares, UnitArea.squareKilometers, UnitArea.squareFeet, UnitArea.acres]
            case .data: [UnitInformationStorage.bytes, UnitInformationStorage.kilobytes, UnitInformationStorage.megabytes, UnitInformationStorage.gigabytes, UnitInformationStorage.terabytes, UnitInformationStorage.bits, UnitInformationStorage.megabits]
            case .time: [UnitDuration.seconds, UnitDuration.minutes, UnitDuration.hours]
            }
        }
    }

    var kind: Kind = .length { didSet { if kind != oldValue { from = 0; to = min(1, kind.units.count - 1) } } }
    var from = 2
    var to = 3
    var input = "1"

    var result: String {
        let v = Double(input.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: " ", with: "")) ?? 0
        let u = kind.units
        guard from < u.count, to < u.count else { return "" }
        let r = Measurement(value: v, unit: u[from]).converted(to: u[to]).value
        return Calculator.format((r * 1e8).rounded() / 1e8)
    }

    static func symbol(_ u: Dimension) -> String {
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .medium
        return f.string(from: u)
    }

    func swap() { (from, to) = (to, from); input = result }
}

private struct ConverterCard: View {
    @Bindable var c: Converter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $c.kind) {
                ForEach(Converter.Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            HStack(spacing: 8) {
                TextField("", text: $c.input)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15, design: .rounded))
                    .frame(width: 120)
                unitPicker($c.from)
            }
            HStack(spacing: 8) {
                Text(c.result)
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .textSelection(.enabled)
                    .frame(width: 120, alignment: .leading)
                unitPicker($c.to)
            }
            HStack {
                Button { c.swap() } label: { Label(String(localized: "Поменять"), systemImage: "arrow.up.arrow.down") }
                    .buttonStyle(.secondary)
                Spacer()
                Button(String(localized: "Скопировать")) {
                    copyToPasteboard(c.result, toast: String(localized: "Скопировано: \(c.result)"))
                }
                .buttonStyle(.primary).fixedSize()
            }
        }
    }

    private func unitPicker(_ sel: Binding<Int>) -> some View {
        Picker("", selection: sel) {
            ForEach(Array(c.kind.units.enumerated()), id: \.offset) { i, u in Text(Converter.symbol(u)).tag(i) }
        }
        .pickerStyle(.menu).labelsHidden().frame(width: 130)
    }
}

// MARK: QR-код

@Observable final class QRState {
    nonisolated deinit {}
    var text = ""

    func prefillFromClipboard() {
        if text.isEmpty, let s = ToolWidgets.clipboardText { text = s }
    }

    var image: NSImage? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(t.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: out.extent.width / 2, height: out.extent.height / 2))
    }
}

private struct QRCard: View {
    @Bindable var s: QRState

    var body: some View {
        VStack(spacing: 10) {
            TextField(String(localized: "Текст или ссылка"), text: $s.text)
                .textFieldStyle(.roundedBorder)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white)
                if let img = s.image {
                    Image(nsImage: img).resizable().interpolation(.none).padding(12)
                } else {
                    Image(systemName: "qrcode").font(.system(size: 50)).foregroundStyle(.gray.opacity(0.4))
                }
            }
            .frame(width: 190, height: 190)
            Button(String(localized: "Скопировать картинку")) {
                guard let img = s.image else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([img])
                Toasts.shared.show(String(localized: "QR-код скопирован"), symbol: "qrcode", tint: Palette.success)
            }
            .buttonStyle(.primary).disabled(s.image == nil)
        }
    }
}

// MARK: Текст

@Observable final class TextState {
    nonisolated deinit {}
    var text = ""

    func prefillFromClipboard() {
        if text.isEmpty, let s = ToolWidgets.clipboardText { text = s }
    }

    enum Op: String, CaseIterable, Identifiable {
        case upper, lower, title, sentence, camel, snake, kebab, trim, oneLine, sortLines, uniqueLines, b64e, b64d, urle, urld
        var id: String { rawValue }
        var title: String {
            switch self {
            case .upper: "ABC"
            case .lower: "abc"
            case .title: "Abc Def"
            case .sentence: String(localized: "Как в предложении")
            case .camel: "camelCase"
            case .snake: "snake_case"
            case .kebab: "kebab-case"
            case .trim: String(localized: "Убрать лишние пробелы")
            case .oneLine: String(localized: "В одну строку")
            case .sortLines: String(localized: "Сортировать строки")
            case .uniqueLines: String(localized: "Без повторов")
            case .b64e: "Base64 →"
            case .b64d: "← Base64"
            case .urle: "URL →"
            case .urld: "← URL"
            }
        }
    }

    func apply(_ op: Op) {
        let t = text
        let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        switch op {
        case .upper: text = t.uppercased()
        case .lower: text = t.lowercased()
        case .title: text = t.capitalized
        case .sentence:
            let l = t.lowercased()
            text = l.prefix(1).uppercased() + l.dropFirst()
        case .camel:
            text = words.enumerated().map { i, w in i == 0 ? w.lowercased() : w.prefix(1).uppercased() + w.dropFirst().lowercased() }.joined()
        case .snake: text = words.map { $0.lowercased() }.joined(separator: "_")
        case .kebab: text = words.map { $0.lowercased() }.joined(separator: "-")
        case .trim:
            text = t.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        case .oneLine: text = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        case .sortLines: text = t.split(separator: "\n").sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .uniqueLines:
            var seen = Set<Substring>()
            text = t.split(separator: "\n").filter { seen.insert($0).inserted }.joined(separator: "\n")
        case .b64e: text = Data(t.utf8).base64EncodedString()
        case .b64d:
            if let d = Data(base64Encoded: t.trimmingCharacters(in: .whitespacesAndNewlines)), let s = String(data: d, encoding: .utf8) { text = s }
        case .urle: text = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?"))) ?? t
        case .urld: text = t.removingPercentEncoding ?? t
        }
    }

    var stats: String {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        return String(localized: "\(text.count) знаков · \(words) слов · \(lines) строк")
    }
}

private struct TextCard: View {
    @Bindable var s: TextState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $s.text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
                .frame(height: 110)
            ScrollView {
                FlowChips(items: TextState.Op.allCases.map { ($0.id, $0.title) }) { id in
                    if let op = TextState.Op(rawValue: id) { s.apply(op) }
                }
            }
            .frame(height: 124)
            HStack {
                Text(s.stats).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Скопировать")) {
                    copyToPasteboard(s.text, toast: String(localized: "Текст скопирован"))
                }
                .buttonStyle(.primary).fixedSize().disabled(s.text.isEmpty)
            }
        }
    }
}

/// Кнопки-пилюли, переносятся на новую строку.
struct FlowChips: View {
    let items: [(String, String)]
    let tap: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.0) { id, title in
                Button { tap(id) } label: {
                    Text(title).font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > w, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing
            row = max(row, sz.height)
        }
        return CGSize(width: w, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing
            row = max(row, sz.height)
        }
    }
}

// MARK: Словарь

@Observable final class DictState {
    nonisolated deinit {}
    var query = ""
    private(set) var word = ""
    private(set) var definition: String?

    /// Толкование из словарей macOS (те же, что в приложении «Словарь»).
    func lookUp() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        word = q
        let range = CFRange(location: 0, length: (q as NSString).length)
        definition = DCSCopyTextDefinition(nil, q as CFString, range)?.takeRetainedValue() as String?
    }

    func openInApp() {
        let q = (word.isEmpty ? query : word).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        if let u = URL(string: "dict://\(q)") { NSWorkspace.shared.open(u) }
        DockExtras.shared.closeCard()
    }
}

private struct DictCard: View {
    @Bindable var s: DictState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(String(localized: "Слово"), text: $s.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { s.lookUp() }
                Button(String(localized: "Найти")) { s.lookUp() }.buttonStyle(.primary).fixedSize()
            }
            ScrollView {
                Group {
                    if let d = s.definition {
                        Text(d).font(.system(size: 12)).textSelection(.enabled)
                    } else if !s.word.isEmpty {
                        Text(String(localized: "В словарях macOS нет «\(s.word)»")).foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "Введите слово и нажмите Return")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !s.word.isEmpty {
                Button(String(localized: "Открыть в «Словаре»")) { s.openInApp() }.buttonStyle(.secondary)
            }
        }
    }
}
