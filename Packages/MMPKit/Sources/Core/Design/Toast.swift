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
    public static let shared = Toasts()

    /// Ставит модуль «Остров» на время своей работы.
    public weak var presenter: ToastPresenter?

    private let panel: NSPanel
    private let model = ToastModel()
    private var hideWork: DispatchWorkItem?
    private static let size = NSSize(width: 420, height: 64)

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
            panel.setFrameOrigin(NSPoint(x: s.frame.midX - Self.size.width / 2, y: s.visibleFrame.maxY - Self.size.height - 4))
        }
        model.text = text; model.symbol = symbol; model.tint = tint
        panel.orderFrontRegardless()
        model.visible = true
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.visible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if !self.model.visible { self.panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}

@Observable final class ToastModel {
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
                Text(model.text).font(Typo.body).foregroundStyle(Palette.textPrimary)
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 36)
            .background(Palette.panelSolid, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.panelBorder))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
            .scaleEffect(model.visible ? 1 : 0.95, anchor: .top)
            .blur(radius: model.visible ? 0 : 3)
            .opacity(model.visible ? 1 : 0)
            .animation(model.visible ? Springs.panel : .easeOut(duration: 0.16), value: model.visible)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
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
