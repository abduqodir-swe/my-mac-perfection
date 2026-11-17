import Observation
import SwiftUI

/// Что модули добавляют в остров, не зная о нём: свои вкладки развёрнутого острова и значок в крыльях в покое.
/// Остров (модуль «Остров») читает это и рисует; без острова — просто ничего не видно.
@Observable public final class IslandExtras {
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

    public private(set) var tabs: [Tab] = []
    public private(set) var live: [String: Live] = [:]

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
