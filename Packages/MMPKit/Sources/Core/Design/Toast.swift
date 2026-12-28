import AppKit
import SwiftUI

/// Короткая форма тоста для крыльев острова: слева подпись, справа значение.
public struct ToastWings: Sendable {
    public let leading: String
    public let trailing: String?
    public init(_ leading: String, _ trailing: String? = nil) { self.leading = leading; self.trailing = trailing }
}

public struct ToastMessage: Sendable {
    public let text: String
    public let symbol: String
    public let tint: Color
    public let wings: ToastWings?
}

/// Кто может показать тост вместо панели — остров на экране с челкой.
/// Возвращает false, если на этом экране показать не может.
public protocol ToastPresenter: AnyObject {
    func present(_ message: ToastMessage, on screen: NSScreen) -> Bool
}

/// Тост: пилюля-панель со значком и короткой фразой у верхнего края активного экрана.
/// На экране с челкой тост показывает остров (если модуль «Остров» работает).
public final class Toasts {
    nonisolated deinit {}
    public static let shared = Toasts()

    /// Ставит модуль «Остров» на время своей работы.
    public weak var presenter: ToastPresenter?

    private let panel: NSPanel
    private let model = ToastModel()
    private var hideWork: DispatchWorkItem?
    /// С запасом под тень: сама пилюля 36 pt.
    private static let size = NSSize(width: 420, height: 72)

    private init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ToastView(model: model))
        CaptureExclusion.add(panel)
    }

    /// Новое сообщение сразу заменяет предыдущее.
    public func show(_ text: String, symbol: String = "checkmark.circle.fill", tint: Color = Palette.success,
                     wings: ToastWings? = nil, on target: NSScreen? = nil) {
        let screen = target ?? NSScreen.underMouse
        let message = ToastMessage(text: text, symbol: symbol, tint: tint, wings: wings)
        if let s = screen, let presenter, presenter.present(message, on: s) {
            hideWork?.cancel()
            model.visible = false
            panel.orderOut(nil)
            return
        }
        if let s = screen {
            panel.setFrameOrigin(NSPoint(x: s.frame.midX - Self.size.width / 2, y: s.visibleFrame.maxY - Self.size.height))
        }
        model.text = text; model.symbol = symbol; model.tint = tint
        panel.appearance = PanelStyle.appearance
        panel.orderFrontRegardless()
        model.visible = true
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.visible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if !self.model.visible { self.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}

@Observable final class ToastModel {
    nonisolated deinit {}
    var visible = false
    var text = ""
    var symbol = "checkmark.circle.fill"
    var tint = Palette.success
}

struct ToastView: View {
    let model: ToastModel
    var body: some View {
        VStack {
            HStack(spacing: Spacing.s) {
                Image(systemName: model.symbol).foregroundStyle(model.tint)
                Text(model.text).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 36)
            .floatingSurface(radius: 18)
            .scaleEffect(model.visible ? 1 : 0.95, anchor: .top)
            .opacity(model.visible ? 1 : 0)
            // Уходит быстрее, чем появляется.
            .animation(model.visible ? Springs.panel : .easeOut(duration: 0.14), value: model.visible)
            .padding(.top, 8)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelLook()
    }
}

extension View {
    /// Плашка в стиле плавающих панелей: та же заливка, обводка и тень, только тень мельче.
    /// Для тостов, предложений, переключателя окон, установщика и подсказки ⌘Q.
    public func floatingSurface(radius: CGFloat = Radius.panel) -> some View {
        modifier(FloatingSurface(radius: radius))
    }
}

private struct FloatingSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.themeStyle) private var style
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if style == .native {
            content.systemSurface(radius: min(radius, 14))
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.2), radius: 16, y: 8)
        } else {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content.background(Palette.panelSolid, in: shape)
                .overlay(shape.strokeBorder(Palette.panelBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
        }
    }
}

extension NSScreen {
    /// Экран под курсором, иначе главный. NSMouseInRect, а не frame.contains: курсор на верхней кромке
    /// (maxY) тоже на экране.
    public static var underMouse: NSScreen? {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
    }
}

public enum Haptics {
    /// Тактильный отклик трекпада: прилипание, сброс файла, край шкалы.
    public static func tap() {
        onTap?()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Отдача трекпада трясёт корпус — «Стуки по корпусу» на это время замолкают.
    public static var onTap: (() -> Void)?
}
