import AppKit
import SwiftUI

/// Предложение с кнопкой: «Telegram удалён · осталось 56 МБ — Дочистить». Модуль не знает, кто его покажет:
/// на экране с челкой — остров строкой из-под выреза, иначе — плашка сверху экрана.
public struct OfferMessage: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    /// Значок файла или приложения по пути (если нет — `symbol`).
    public let iconPath: String?
    /// Готовый значок (приложения уже нет на месте — по пути его не взять).
    public let image: NSImage?
    public let symbol: String
    public let tint: Color
    public let actionTitle: String
    public let action: () -> Void
    /// Сколько держится, если не наведён курсор.
    public let seconds: TimeInterval

    public init(title: String, subtitle: String, iconPath: String? = nil, image: NSImage? = nil, symbol: String = "sparkles",
                tint: Color = Palette.success, actionTitle: String, seconds: TimeInterval = 12, action: @escaping () -> Void) {
        self.title = title; self.subtitle = subtitle; self.iconPath = iconPath; self.image = image; self.symbol = symbol
        self.tint = tint; self.actionTitle = actionTitle; self.seconds = seconds; self.action = action
    }

    public static func == (a: OfferMessage, b: OfferMessage) -> Bool { a.id == b.id }

    public var icon: NSImage? { image ?? iconPath.map { NSWorkspace.shared.icon(forFile: $0) } }
}

/// Кто показывает предложения вместо плашки — остров. Возвращает false, если на этом экране не может.
public protocol OfferPresenter: AnyObject {
    func present(_ offer: OfferMessage, on screen: NSScreen) -> Bool
}

public final class Offers {
    nonisolated deinit {}
    public static let shared = Offers()

    /// Ставит модуль «Остров» на время своей работы.
    public weak var presenter: OfferPresenter?

    private var panel: NSPanel?
    private let model = OfferPanelModel()
    private var hideWork: DispatchWorkItem?
    /// С запасом под тень: сама плашка 56 pt.
    private static let size = NSSize(width: 460, height: 88)

    private init() {}

    public func show(_ offer: OfferMessage, on target: NSScreen? = nil) {
        guard let screen = target ?? NSScreen.underMouse else { return }
        if let presenter, presenter.present(offer, on: screen) { return }
        let p = panel ?? makePanel()
        panel = p
        p.setFrameOrigin(NSPoint(x: screen.frame.midX - Self.size.width / 2, y: screen.visibleFrame.maxY - Self.size.height))
        model.offer = offer
        model.close = { [weak self] in self?.hide() }
        p.appearance = PanelStyle.appearance
        p.orderFrontRegardless()
        model.visible = true
        schedule(offer.seconds)
    }

    private func schedule(_ seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Курсор на плашке — держим.
            if self.model.hovering { self.schedule(1.5); return }
            self.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        model.visible = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            if self?.model.visible == false { self?.panel?.orderOut(nil) }
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: OfferPanelView(model: model))
        return p
    }
}

@Observable final class OfferPanelModel {
    nonisolated deinit {}
    var offer: OfferMessage?
    var visible = false
    var hovering = false
    @ObservationIgnored var close: () -> Void = {}
}

/// Содержимое предложения, общее для острова и плашки: значок, факт, подробность, кнопка.
/// Цвет модуля только у значка-символа, кнопка — акцент.
public struct OfferRow: View {
    let offer: OfferMessage
    let done: () -> Void

    public init(offer: OfferMessage, done: @escaping () -> Void) { self.offer = offer; self.done = done }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            if let icon = offer.icon {
                Image(nsImage: icon).resizable().frame(width: 26, height: 26)
            } else {
                Image(systemName: offer.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(offer.tint).frame(width: 26)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(offer.title).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(offer.subtitle).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            Button(offer.actionTitle) {
                offer.action()
                done()
            }
            .buttonStyle(OfferButtonStyle())
        }
    }
}

struct OfferButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.themeStyle) private var style

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(style == .native ? Color.white : Palette.onAccent)
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(style.accent))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

struct OfferPanelView: View {
    let model: OfferPanelModel

    var body: some View {
        VStack {
            if let o = model.offer {
                OfferRow(offer: o, done: model.close)
                    .padding(.horizontal, Spacing.l)
                    .frame(height: 56)
                    .floatingSurface(radius: Radius.panel)
                    .onHover { model.hovering = $0 }
                    .scaleEffect(model.visible ? 1 : 0.95, anchor: .top)
                    .opacity(model.visible ? 1 : 0)
                    // Уходит быстрее, чем появляется.
                    .animation(model.visible ? Springs.panel : .easeOut(duration: 0.14), value: model.visible)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelLook()
    }
}
