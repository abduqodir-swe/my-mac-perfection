import AppKit
import Observation
import SwiftUI

/// Виджеты для Дока, которые приносят модули, не зная о нём (как `IslandExtras` для острова).
/// Док (модуль «Док») читает их и рисует: в полосе — короткое лицо виджета, по долгому нажатию — карточка.
@Observable public final class DockExtras {
    nonisolated deinit {}
    public static let shared = DockExtras()

    /// Раздел в списке виджетов.
    public enum Group: String, CaseIterable, Sendable {
        case time, focus, media, mac, tools, developer

        public var title: String {
            switch self {
            case .time: String(localized: "Время")
            case .focus: String(localized: "Фокус")
            case .media: String(localized: "Музыка")
            case .mac: String(localized: "Ваш Mac")
            case .tools: String(localized: "Инструменты")
            case .developer: String(localized: "Разработчику")
            }
        }
    }

    /// Лицо виджета в полосе Дока: значок (или кольцо доли, или картинка), крупное значение и подпись.
    public struct Face {
        public var symbol: String
        public var tint: Color
        public var value: String
        public var label: String
        /// Доля 0…1 — кольцо вокруг значка.
        public var progress: Double?
        /// Картинка вместо значка (обложка альбома).
        public var image: NSImage?
        /// Значок «идёт» (отсчёт, запись): кольцо и значок ярче.
        public var active: Bool

        public init(symbol: String, tint: Color, value: String, label: String, progress: Double? = nil,
                    image: NSImage? = nil, active: Bool = false) {
            self.symbol = symbol; self.tint = tint; self.value = value; self.label = label
            self.progress = progress; self.image = image; self.active = active
        }
    }

    public struct Widget: Identifiable {
        public let id: String
        public let title: String
        public let symbol: String
        public let tint: Color
        public let group: Group
        public let face: () -> Face
        /// Быстрое действие по щелчку. nil — щелчок открывает карточку.
        public let tap: (() -> Void)?
        /// Карточка по долгому нажатию (и по щелчку, если быстрого действия нет).
        public let card: (() -> AnyView)?
        public let cardSize: CGSize
        /// Виджет показан (true) или убран (false) — включить или выключить замеры.
        public let watch: ((Bool) -> Void)?

        public init(id: String, title: String, symbol: String, tint: Color, group: Group,
                    cardSize: CGSize = CGSize(width: 300, height: 220),
                    tap: (() -> Void)? = nil, watch: ((Bool) -> Void)? = nil,
                    face: @escaping () -> Face, card: (() -> AnyView)? = nil) {
            self.id = id; self.title = title; self.symbol = symbol; self.tint = tint; self.group = group
            self.cardSize = cardSize; self.tap = tap; self.watch = watch; self.face = face; self.card = card
        }
    }

    public private(set) var widgets: [Widget] = []

    private init() {}

    public func add(_ w: Widget) {
        widgets.removeAll { $0.id == w.id }
        widgets.append(w)
    }

    public func remove(_ id: String) { widgets.removeAll { $0.id == id } }

    public func widget(_ id: String) -> Widget? { widgets.first { $0.id == id } }

    /// Закрыть открытую карточку (например, после действия в ней).
    public var closeCard: () -> Void = {}

    // MARK: Связь с модулем «Окна»

    /// Значок приложения нашего Дока под указателем: для превью окон.
    public struct HoveredApp: Equatable {
        public let pid: pid_t
        /// Рамка значка в координатах экрана (начало внизу слева).
        public let frame: CGRect
        /// Сторона экрана, у которой Док.
        public let edge: Edge
        /// Толщина Дока с увеличенными значками: превью встаёт за ней.
        public let band: CGFloat
        public init(pid: pid_t, frame: CGRect, edge: Edge, band: CGFloat) {
            self.pid = pid; self.frame = frame; self.edge = edge; self.band = band
        }
    }

    /// Работает наш Док (системный спрятан): превью окон смотрят на него, а не на системный.
    public var ownDockActive = false
    public var hoveredApp: HoveredApp?
    /// Превью окон на экране — Док не прячется.
    public var previewVisible = false
    /// Щелчок по значку активного приложения в нашем Доке: модуль «Окна» делает своё действие
    /// (свернуть, скрыть, перебрать окна). true — сделал, открывать приложение не нужно.
    public var frontClick: ((pid_t) -> Bool)?
}
