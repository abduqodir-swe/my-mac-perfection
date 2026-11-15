import AppKit
import Core
import SwiftUI

/// Что показывает правое крыло.
enum WingValue: Equatable {
    case text(String)
    case meter(Double)
    case symbol(String)
}

/// Содержимое крыльев: слева значок и короткая подпись, справа значение.
struct Wings: Equatable {
    var symbol: String
    var tint: Color
    var leading: String?
    var trailing: WingValue?
    /// Вид события: повтор того же вида (громкость ещё раз) обновляет значение на месте.
    var kind: String = ""
}

/// Сообщение, которое не помещается в крылья: остров опускается ниже выреза строкой.
struct Banner: Equatable {
    var symbol: String
    var tint: Color
    var text: String
}

enum IslandContent: Equatable {
    case idle
    case wings(Wings)
    case banner(Banner)

    var isIdle: Bool { self == .idle }
}

/// Состояние острова на одном экране. Вид рисует размер и содержимое по нему;
/// размер считается здесь, чтобы окно знало, где у острова край (для наведения).
@Observable final class IslandModel {
    var geometry: IslandGeometry
    var content: IslandContent = .idle
    /// Номер показа: новое событие того же вида заново проигрывает появление содержимого.
    var revision = 0
    var hovering = false

    init(geometry: IslandGeometry) { self.geometry = geometry }

    var notch: CGSize { geometry.notchSize }

    /// Размер тела острова (без «ушей» у верхнего края).
    var bodySize: CGSize {
        let w = notch.width, h = notch.height
        switch content {
        case .idle:
            if !geometry.hasNotch { return CGSize(width: w, height: 0) }
            return hovering ? CGSize(width: w + 18, height: h + 3) : CGSize(width: w - 2, height: h - 1)
        case .wings(let wings):
            return CGSize(width: w + 2 * Self.side(for: wings), height: h + 4)
        case .banner(let b):
            let textW = Self.width(b.text, weight: .medium)
            let body = textW + 18 + Spacing.s + 2 * Spacing.xxl
            return CGSize(width: min(max(body, w + 120), Self.maxBannerWidth), height: h + Self.bannerBand)
        }
    }

    /// Радиус нижних углов.
    var bottomRadius: CGFloat {
        switch content {
        case .idle: hovering ? 13 : 10
        case .wings, .banner: Radius.islandWings
        }
    }

    /// Радиус вогнутых «ушей», которыми остров переходит в верхний край экрана.
    var earRadius: CGFloat {
        switch content {
        case .idle: hovering ? 6 : 0
        case .wings, .banner: 7
        }
    }

    var visible: Bool { geometry.hasNotch || !content.isIdle }

    static let wingSide: CGFloat = 97
    static let bannerBand: CGFloat = 34
    static let maxBannerWidth: CGFloat = 620
    static let wingPadding: CGFloat = 14

    /// Ширина одного крыла: стандартные 97 pt или больше, если подпись длиннее. Крылья симметричны,
    /// чтобы остров оставался по центру выреза.
    static func side(for wings: Wings) -> CGFloat {
        // Значки батареи шире обычных: закладываем под значок 26 pt.
        let icon: CGFloat = wings.symbol.hasPrefix("battery") ? 26 : 18
        let leading = wings.leading.map { icon + 6 + width($0, weight: .semibold) } ?? icon
        let trailing: CGFloat = switch wings.trailing {
        case .text(let t): width(t, weight: .semibold)
        case .meter: 58
        case .symbol: icon
        case nil: 0
        }
        return max(wingSide, ceil(max(leading, trailing)) + wingPadding + 10)
    }

    static func width(_ text: String, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
