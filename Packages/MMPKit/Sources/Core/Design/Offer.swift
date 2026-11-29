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
    public static let shared = Offers()

    /// Ставит модуль «Остров» на время своей работы.
    public weak var presenter: OfferPresenter?

    private var panel: NSPanel?
    private let model = OfferPanelModel()
    private var hideWork: DispatchWorkItem?
    private static let size = NSSize(width: 460, height: 76)

    private init() {}

    public func show(_ offer: OfferMessage, on target: NSScreen? = nil) {
        guard let screen = target ?? NSScreen.underMouse else { return }
        if let presenter, presenter.present(offer, on: screen) { return }
        let p = panel ?? makePanel()
        panel = p
        p.setFrameOrigin(NSPoint(x: screen.frame.midX - Self.size.width / 2, y: screen.visibleFrame.maxY - Self.size.height - 6))
        model.offer = offer
        model.close = { [weak self] in self?.hide() }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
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
    var offer: OfferMessage?
    var visible = false
    var hovering = false
    @ObservationIgnored var close: () -> Void = {}
}

/// Содержимое предложения — общее для острова и плашки: значок, две строки, кнопка.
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
            VStack(alignment: .leading, spacing: 0) {
                Text(offer.title).font(Typo.caption.weight(.semibold)).foregroundStyle(offer.tint).lineLimit(1)
                Text(offer.subtitle).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            Button(offer.actionTitle) {
                offer.action()
                done()
            }
            .buttonStyle(OfferButtonStyle(tint: offer.tint))
        }
    }
}

struct OfferButtonStyle: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(tint))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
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
                    .background(Palette.panelSolid, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.panelBorder))
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
                    .onHover { model.hovering = $0 }
                    .scaleEffect(model.visible ? 1 : 0.92, anchor: .top)
                    .opacity(model.visible ? 1 : 0)
                    .animation(model.visible ? Springs.panel : .easeOut(duration: 0.16), value: model.visible)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}
