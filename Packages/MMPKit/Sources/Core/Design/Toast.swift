import AppKit
import SwiftUI

/// Тост: пилюля-панель со значком и короткой фразой у верхнего края активного экрана.
/// В фазе 3 подтверждения на экране с челкой переедут в «крылья» острова.
public final class Toasts {
    public static let shared = Toasts()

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
    }

    /// Новое сообщение сразу заменяет предыдущее.
    public func show(_ text: String, symbol: String = "checkmark.circle.fill", tint: Color = Palette.success) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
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
            .scaleEffect(model.visible ? 1 : 0.9, anchor: .top)
            .opacity(model.visible ? 1 : 0)
            .animation(Springs.panel, value: model.visible)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

public enum Haptics {
    /// Тактильный отклик трекпада: прилипание, сброс файла, край шкалы.
    public static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
