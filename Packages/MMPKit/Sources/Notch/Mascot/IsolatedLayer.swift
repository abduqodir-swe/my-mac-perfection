import AppKit
import SwiftUI

/// Отдельный граф SwiftUI для того, что перерисовывается каждый кадр (холст маскота).
/// Внутри своего NSHostingView кадр обновляет только этот вид, а не всё дерево острова
/// с его раскладкой, — так анимация маскота стоит в разы дешевле.
struct IsolatedLayer<Content: View>: NSViewRepresentable {
    let content: Content
    /// Постоянный размер холста: раскладка острова берёт его, не спрашивая вложенный вид.
    var fixed: CGSize?
    /// Ключ входа: пока он тот же, корень вложенного вида не переставляется.
    var key: AnyHashable?

    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    init(size: CGSize, key: AnyHashable, @ViewBuilder _ content: () -> Content) {
        self.content = content()
        self.fixed = size
        self.key = key
    }

    final class Coordinator {
        nonisolated deinit {}
        var key: AnyHashable?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> IsolatedHostView<Content> {
        context.coordinator.key = key
        return IsolatedHostView(rootView: content)
    }

    func updateNSView(_ v: IsolatedHostView<Content>, context: Context) {
        // Тот же вход — не трогаем корень: иначе вложенный граф пересчитывается с каждым обновлением острова.
        if let key, context.coordinator.key == key { return }
        context.coordinator.key = key
        v.hosting.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IsolatedHostView<Content>, context: Context) -> CGSize? {
        fixed
    }
}

/// Простая обёртка над вложенным NSHostingView: его пересчёты размеров и ограничений
/// не уходят наружу, в раскладку острова. Щелчки проходят насквозь.
final class IsolatedHostView<Content: View>: NSView {
    nonisolated deinit {}
    let hosting: PassThroughHostingView<Content>

    init(rootView: Content) {
        hosting = PassThroughHostingView(rootView: rootView)
        // Размер задаёт остров снаружи; изнутри ничего не пересчитываем.
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        super.init(frame: .zero)
        addSubview(hosting)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if hosting.frame != bounds { hosting.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Слой только для рисования: щелчки проходят сквозь него к острову.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    nonisolated deinit {}
    required init(rootView: Content) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
