import AppKit
import Core
import SwiftUI

/// Заглушка: вид пишется отдельно.
struct GlanceHome: View {
    let model: IslandModel

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: max(IslandModel.homeWidth, m.notch.width + 160), height: m.notch.height + m.homeBand)
    }

    var body: some View { CardsHome(model: model) }
}
