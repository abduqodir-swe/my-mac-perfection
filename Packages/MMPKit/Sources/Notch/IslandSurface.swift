import AppKit
import Core
import SwiftUI

/// Чем залит остров (выбор в настройках «Острова»).
enum IslandSurface: String, CaseIterable, Identifiable {
    case black, glass, frosted, gradient, radial, solid
    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: String(localized: "Чёрный")
        case .glass: String(localized: "Жидкое стекло")
        case .frosted: String(localized: "Матовый")
        case .gradient: String(localized: "Градиент")
        case .radial: String(localized: "Радиальный")
        case .solid: String(localized: "Свой цвет")
        }
    }

    var about: String {
        switch self {
        case .black: String(localized: "Сливается с вырезом экрана")
        case .glass: String(localized: "Прозрачное стекло с бликом — сквозь него видны обои")
        case .frosted: String(localized: "Тёмное матовое стекло, обои еле видны")
        case .gradient: String(localized: "Переход между двумя своими цветами")
        case .radial: String(localized: "Свечение из центра острова к краям")
        case .solid: String(localized: "Любой сплошной цвет")
        }
    }

    /// Нужны ли свои цвета.
    var usesColors: Bool { self == .gradient || self == .radial || self == .solid }

    static let key = "module.notch.surface"
    static let colorAKey = "module.notch.surface.colorA"
    static let colorBKey = "module.notch.surface.colorB"
    static let realNotchKey = "module.notch.surface.realNotch"

    static var current: IslandSurface { IslandSurface(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .black }
    static var colorA: Color { Color(hex: UInt32(UserDefaults.standard.object(forKey: colorAKey) as? Int ?? 0x1B1B3A)) }
    static var colorB: Color { Color(hex: UInt32(UserDefaults.standard.object(forKey: colorBKey) as? Int ?? 0x5B2A86)) }
    /// У настоящего выреза прозрачный или цветной остров не сливается с чёрной вырезкой экрана — по умолчанию там чёрный.
    static var onRealNotch: Bool { UserDefaults.standard.bool(forKey: realNotchKey) }
}

/// Заливка острова по выбранному виду. Форма — та же, что у острова (вырез или парящая капсула).
struct IslandFill<S: Shape>: View {
    let shape: S
    let surface: IslandSurface

    var body: some View {
        switch surface {
        case .black:
            shape.fill(Palette.island)
        case .glass:
            // Лёгкое затемнение под стеклом: белый текст читается и на светлых обоях.
            Color.clear
                .glassEffect(.regular.tint(.black.opacity(0.28)), in: shape)
        case .frosted:
            ZStack {
                BehindWindowMaterial(.hudWindow)
                Color.black.opacity(0.38)
            }
            .clipShape(shape)
            .overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 1))
        case .gradient:
            shape.fill(LinearGradient(colors: [IslandSurface.colorA, IslandSurface.colorB], startPoint: .leading, endPoint: .trailing))
        case .radial:
            shape.fill(RadialGradient(colors: [IslandSurface.colorB, IslandSurface.colorA, .black],
                                      center: .top, startRadius: 0, endRadius: 320))
        case .solid:
            shape.fill(IslandSurface.colorA)
        }
    }
}

/// Цвет шкал громкости и яркости.
enum HUDColorMode: String, CaseIterable, Identifiable {
    /// Цвет события (громкость — свой, яркость — свой): как было.
    case color
    /// Цвет обложки играющей песни.
    case artwork
    /// Переход от холодного к тёплому по шкале.
    case gradient
    var id: String { rawValue }

    var title: String {
        switch self {
        case .color: String(localized: "Цветной")
        case .artwork: String(localized: "Под обложку")
        case .gradient: String(localized: "Градиент")
        }
    }

    static let key = "module.notch.hudColor"
    static var current: HUDColorMode { HUDColorMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .color }

    /// Цвет сегмента `i` из `count`.
    func color(_ i: Int, of count: Int, tint: Color) -> Color {
        switch self {
        case .color:
            return tint
        case .artwork:
            return ArtworkAccent.latest ?? tint
        case .gradient:
            let k = Double(i) / Double(max(count - 1, 1))
            return Color(red: 0.31 + 0.69 * k, green: 0.76 - 0.32 * k, blue: 1.0 - 0.36 * k)
        }
    }
}

/// Цвет обложки: средний цвет картинки, подтянутый по яркости, чтобы светился на чёрном.
enum ArtworkAccent {
    private(set) static var latest: Color?
    private static var cache: [Int: Color] = [:]

    static func update(_ info: NowPlayingInfo?) {
        guard let info, let image = info.artwork else { return }
        if let c = cache[info.artworkID] { latest = c; return }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = data.assumingMemoryBound(to: UInt8.self)
        let ns = NSColor(red: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[2]) / 255, alpha: 1)
        // Тёмные и серые обложки дали бы тусклую шкалу: яркость и насыщенность не ниже порога.
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let c = Color(hue: h, saturation: max(s, 0.45), brightness: max(b, 0.85))
        cache[info.artworkID] = c
        latest = c
    }
}
