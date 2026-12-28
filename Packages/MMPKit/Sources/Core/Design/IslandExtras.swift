import Observation
import SwiftUI

/// Что модули добавляют в остров, не зная о нём: свои вкладки развёрнутого острова, виджеты «Главной»
/// и значок в крыльях в покое.
/// Остров (модуль «Остров») читает это и рисует; без острова — просто ничего не видно.
@Observable public final class IslandExtras {
    nonisolated deinit {}
    public static let shared = IslandExtras()

    /// Вкладка развёрнутого острова.
    public struct Tab: Identifiable {
        public let id: String
        public let symbol: String
        public let title: String
        public let height: CGFloat
        public let view: () -> AnyView
        public init(id: String, symbol: String, title: String, height: CGFloat = 200, view: @escaping () -> AnyView) {
            self.id = id; self.symbol = symbol; self.title = title; self.height = height; self.view = view
        }
    }

    /// Значок в покое: слева от выреза — символ, справа — короткий текст («1:23», «∞»).
    public struct Live: Equatable {
        public let symbol: String
        public let tint: Color
        public let text: String
        public init(symbol: String, tint: Color, text: String) { self.symbol = symbol; self.tint = tint; self.text = text }
    }

    /// Виджет «Главной» острова. Вид получает размер карточки: узкая (квадрат) или широкая.
    public struct Widget: Identifiable {
        public let id: String
        public let symbol: String
        public let title: String
        public let tint: Color
        /// Какую вкладку открыть щелчком по карточке (nil — щелчок делает сам виджет).
        public let tab: String?
        public let view: (CGSize) -> AnyView
        /// Краткая сводка — для строк, пилюль и компликаций «Главной».
        public let glance: (() -> Glance)?
        /// Сводку показывают (true) или убрали (false) — модулю включить или выключить замеры.
        public let watch: ((Bool) -> Void)?
        /// Щелчок по сводке (компликации, строке), когда своей вкладки нет: сделать действие сразу…
        public let tap: (() -> Void)?
        /// …или открыть эту вкладку.
        public let glanceTab: String?
        public init(id: String, symbol: String, title: String, tint: Color, tab: String? = nil,
                    glance: (() -> Glance)? = nil, watch: ((Bool) -> Void)? = nil,
                    tap: (() -> Void)? = nil, glanceTab: String? = nil, view: @escaping (CGSize) -> AnyView) {
            self.id = id; self.symbol = symbol; self.title = title; self.tint = tint; self.tab = tab
            self.glance = glance; self.watch = watch; self.tap = tap; self.glanceTab = glanceTab; self.view = view
        }
    }

    /// Виджет в одну строку: подпись, живое значение, подробность, доля (кольцо или полоска).
    public struct Glance: Equatable {
        public var value: String
        public var detail: String?
        public var progress: Double?
        /// Насколько это важно сейчас, 0…100 (выше — ближе к «герою»).
        public var relevance: Double
        public init(value: String, detail: String? = nil, progress: Double? = nil, relevance: Double = 0) {
            self.value = value; self.detail = detail; self.progress = progress; self.relevance = relevance
        }
    }

    public private(set) var tabs: [Tab] = []
    public private(set) var live: [String: Live] = [:]
    public private(set) var widgets: [Widget] = []

    public func addWidget(_ w: Widget) {
        widgets.removeAll { $0.id == w.id }
        widgets.append(w)
    }

    public func removeWidget(_ id: String) { widgets.removeAll { $0.id == id } }

    private init() {}

    public func addTab(_ tab: Tab) {
        tabs.removeAll { $0.id == tab.id }
        tabs.append(tab)
    }

    public func removeTab(_ id: String) { tabs.removeAll { $0.id == id } }

    /// nil — убрать значок.
    public func setLive(_ id: String, _ value: Live?) {
        if live[id] != value { live[id] = value }
    }

    /// Какой значок показать (если их несколько — по имени, стабильно).
    public var currentLive: Live? { live.keys.sorted().first.flatMap { live[$0] } }
}
