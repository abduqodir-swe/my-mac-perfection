import AppKit
import SwiftUI

/// Отдельный граф SwiftUI для того, что перерисовывается каждый кадр (холст маскота).
/// Внутри своего NSHostingView кадр обновляет только этот вид, а не всё дерево острова
/// с его раскладкой, — так анимация маскота стоит в разы дешевле.
struct IsolatedLayer<Content: View>: NSViewRepresentable {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    func makeNSView(context: Context) -> PassThroughHostingView<Content> {
        let v = PassThroughHostingView(rootView: content)
        // Размер задаёт остров снаружи; изнутри ничего не пересчитываем.
        v.sizingOptions = []
        return v
    }

    func updateNSView(_ v: PassThroughHostingView<Content>, context: Context) {
        v.rootView = content
    }
}

/// Слой только для рисования: щелчки проходят сквозь него к острову.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
