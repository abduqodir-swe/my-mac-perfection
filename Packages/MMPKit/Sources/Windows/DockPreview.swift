import AppKit
import ApplicationServices
import Core
import SwiftUI
import os

@Observable final class DockPreviewModel {
    nonisolated deinit {}
    var items: [SwitcherItem] = []
    var thumbs: [CGWindowID: NSImage] = [:]
    var visible = false
    var appName = ""
    /// Сторона, с которой Dock: превью растёт от неё.
    var edge: Edge = .bottom
    @ObservationIgnored var onClick: (SwitcherItem) -> Void = { _ in }
    @ObservationIgnored var onClose: (SwitcherItem) -> Void = { _ in }
}

/// Превью окон при наведении на иконку в Dock: над иконкой всплывают окна приложения,
/// щелчок — окно впереди, крестик — закрыть. Уходит, когда курсор покинул и иконку, и превью.
final class DockPreview {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("dockPreview.enabled")
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static let thumbHeight: CGFloat = 76
    static let pad: CGFloat = 8

    let model = DockPreviewModel()
    private let log: Logger
    private let thumbs: ThumbnailStore
    private var panel: NSPanel?
    private var monitors: [Any] = []
    /// Иконка под курсором: приложение и рамка иконки (AX).
    private var item: (pid: pid_t, frame: CGRect)?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var lastCheck: TimeInterval = 0
    /// Значок нашего Дока (модуль «Док»): сторона и толщина полосы — от него, а не от системного Dock.
    private var own: DockExtras.HoveredApp?
    private var debugNoThumbs = false

    init(log: Logger) {
        self.log = log
        // Превью копятся с каждым наведением — держим не больше 40 снимков.
        thumbs = ThumbnailStore(log: log, limit: 40)
        model.onClick = { [weak self] it in
            self?.hide()
            WindowCatalog.focus(it)
        }
        model.onClose = { [weak self] it in
            WindowCatalog.close(it)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.reload() }
        }
    }

    func start() {
        guard monitors.isEmpty else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] _ in self?.moved() }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] e in self?.moved(); return e }) { monitors.append(l) }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        hide()
    }

    func refresh() { Self.isEnabled ? start() : stop() }

    /// Превью видно — для фокуса за курсором (не уводить фокус, пока выбираешь окно).
    var isShowing: Bool { model.visible }

    // MARK: Курсор

    private func moved() {
        let m = NSEvent.mouseLocation
        // Над самим превью — держим.
        if let panel, model.visible, panel.frame.insetBy(dx: -6, dy: -6).contains(m) {
            hideWork?.cancel(); hideWork = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCheck > 0.04 else { return }
        lastCheck = now
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: top - m.y)
        let hit: (pid: pid_t, frame: CGRect)?
        if DockExtras.shared.ownDockActive {
            own = DockExtras.shared.hoveredApp
            hit = own.map { h in (h.pid, CGRect(x: h.frame.minX, y: top - h.frame.maxY, width: h.frame.width, height: h.frame.height)) }
        } else {
            own = nil
            hit = dockItem(at: m, ax: p)
        }
        guard let hit else { leave(); return }
        hideWork?.cancel(); hideWork = nil
        if item?.pid == hit.pid, model.visible || showWork != nil { return }
        item = hit
        showWork?.cancel()
        // Уже показано другое приложение — переключаем сразу; иначе ждём, чтобы не всплывало при пролёте.
        let work = DispatchWorkItem { [weak self] in self?.show() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (model.visible ? 0.05 : 0.35), execute: work)
    }

    private func leave() {
        showWork?.cancel(); showWork = nil
        guard model.visible, hideWork == nil else { if !model.visible { item = nil }; return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Иконка приложения в Dock под курсором. AX спрашиваем, только когда курсор в полосе Dock,
    /// и только у процесса Dock: чужое приложение под курсором (при скрытом Dock) не трогаем.
    private func dockItem(at m: NSPoint, ax p: CGPoint) -> (pid: pid_t, frame: CGRect)? {
        guard DockStrip.contains(m) else { return nil }
        guard let e = DockStrip.element(at: p), AX.string(e, kAXSubroleAttribute) == "AXApplicationDockItem" else { return nil }
        var v2: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXURLAttribute as CFString, &v2)
        guard let url = v2 as? URL, let bid = Bundle(url: url)?.bundleIdentifier,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first,
              let frame = AX.frame(e) else { return nil }
        return (app.processIdentifier, frame)
    }

    // MARK: Показ

    private func show() {
        showWork = nil
        guard Self.isEnabled, let item else { return }
        let items = WindowCatalog.list(only: item.pid)
        guard !items.isEmpty else { hide(); return }
        // Снимки закрытых окон этого приложения и завершённых приложений больше не нужны.
        thumbs.prune(pid: item.pid, keeping: Set(items.map(\.id)))
        let first = NSScreen.screens.first?.frame.maxY ?? 0
        let center = NSPoint(x: item.frame.midX, y: first - item.frame.midY)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) else { return }
        let v = screen.visibleFrame
        // Сторона — из настроек Dock: когда он прячется, visibleFrame его не вычитает, и по ней не понять.
        let sysEdge: Edge = switch DockStrip.side {
        case .left: .leading
        case .right: .trailing
        case .bottom: .bottom
        }
        let edge = own?.edge ?? sysEdge

        var t = Transaction()
        t.disablesAnimations = !model.visible
        withTransaction(t) {
            model.items = items
            model.thumbs = thumbs.images(for: items.map(\.id))
            model.appName = items[0].appName
            model.edge = edge
        }
        let size = Self.size(for: items, maxWidth: v.width - 40)
        let iconRect = NSRect(x: item.frame.minX, y: first - item.frame.maxY, width: item.frame.width, height: item.frame.height)
        // Над всей полосой Dock (с увеличением иконок и подписью), чтобы не закрывать соседние иконки.
        let band = own.map { $0.band + 10 } ?? Self.dockBand + 26
        let f = screen.frame
        var origin: NSPoint
        switch edge {
        case .leading: origin = NSPoint(x: max(iconRect.maxX, f.minX + band) + 8, y: iconRect.midY - size.height / 2)
        case .trailing: origin = NSPoint(x: min(iconRect.minX, f.maxX - band) - 8 - size.width, y: iconRect.midY - size.height / 2)
        default: origin = NSPoint(x: iconRect.midX - size.width / 2, y: max(iconRect.maxY, f.minY + band) + 8)
        }
        origin.x = min(max(origin.x, v.minX + 8), v.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.frame.minY + 4), v.maxY - size.height - 8)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.appearance = PanelStyle.appearance
        panel.orderFrontRegardless()
        withAnimation(Springs.panel) { model.visible = true }
        DockExtras.shared.previewVisible = true
        guard !debugNoThumbs else { return }
        // Снятые за последние секунды окна не переснимаем: ведёшь вдоль Dock и обратно — снимки те же.
        thumbs.refresh(items, maxPixel: 420, maxAge: 5) { [weak self] id, img in
            guard let self, self.model.visible, self.model.items.contains(where: { $0.id == id }) else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.model.thumbs[id] = img }
        }
    }

    private func reload() {
        guard model.visible else { return }
        show()
    }

    func hide() {
        showWork?.cancel(); showWork = nil
        hideWork?.cancel(); hideWork = nil
        item = nil
        debugNoThumbs = false
        thumbs.cancel()
        guard model.visible else { return }
        DockExtras.shared.previewVisible = false
        withAnimation(.easeOut(duration: 0.12)) { model.visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
        }
    }

    /// Толщина полосы Dock: иконка (с увеличением при наведении) и поля.
    static var dockBand: CGFloat { DockStrip.band }

    static func size(for items: [SwitcherItem], maxWidth: CGFloat) -> CGSize {
        let w = items.reduce(CGFloat(0)) { $0 + thumbSize($1, height: thumbHeight).width + 12 } + CGFloat(items.count - 1) * 4
        return CGSize(width: min(w + 2 * pad + 2, maxWidth), height: thumbHeight + 12 + 20 + 2 * pad + 20)
    }

    /// Самопроверка: показать превью приложения (без снимков — на них чужие окна).
    func debugShow(pid: pid_t) {
        item = (pid, CGRect(x: 600, y: (NSScreen.screens.first?.frame.height ?? 900) - 40, width: 50, height: 50))
        debugNoThumbs = true
        model.thumbs = [:]
        show()
        model.thumbs = [:]
    }

    var debugWindowNumber: Int { panel?.windowNumber ?? 0 }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: DockPreviewView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}

struct DockPreviewView: View {
    let model: DockPreviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.appName).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                .padding(.leading, 6)
            HStack(spacing: 4) {
                ForEach(model.items) { it in DockPreviewCard(model: model, item: it) }
            }
        }
        .padding(DockPreview.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(DockPreviewBackground())
        .padding(1)
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.94, anchor: model.edge == .bottom ? .bottom : (model.edge == .leading ? .leading : .trailing))
        .panelLook()
    }
}

private struct DockPreviewBackground: ViewModifier {
    @Environment(\.themeStyle) private var style

    @ViewBuilder func body(content: Content) -> some View {
        if style == .native {
            content.systemSurface(radius: 14)
        } else {
            content
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panelSolid.opacity(0.96)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.panelBorder, lineWidth: 1))
        }
    }
}

struct DockPreviewCard: View {
    let model: DockPreviewModel
    let item: SwitcherItem
    @State private var hover = false

    var body: some View {
        let size = thumbSize(item, height: DockPreview.thumbHeight)
        VStack(spacing: 4) {
            WindowThumb(item: item, image: model.thumbs[item.id], size: size, radius: 6, badge: false)
                .overlay(alignment: .topLeading) {
                    if hover, item.window != nil {
                        Button { model.onClose(item) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.black.opacity(0.7)))
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .accessibilityLabel("Закрыть окно")
                    }
                }
            Text(item.label).font(.system(size: 11)).foregroundStyle(hover ? Palette.textPrimary : Palette.textSecondary)
                .lineLimit(1).frame(width: size.width)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Palette.fillStrong : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.onClick(item) }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self > 0 ? self : nil }
}

/// Полоса Dock у края экрана — по настройкам Dock (при скрытом Dock его рамки нет, а курсор у края всё равно
/// означает «возможно, Dock»). Настройки читаются не чаще раза в 3 с: вызывается на каждый клик и движение мыши.
enum DockStrip {
    enum Side { case bottom, left, right }

    private static var cache: (side: Side, band: CGFloat, at: TimeInterval)?
    private static var dock: (pid: pid_t, element: AXUIElement)?

    private static var config: (side: Side, band: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = cache, now - c.at < 3 { return (c.side, c.band) }
        let d = UserDefaults(suiteName: "com.apple.dock")
        let tile = CGFloat(d?.double(forKey: "tilesize") ?? 0)
        let base: CGFloat = tile > 0 ? tile : 48
        let large = (d?.bool(forKey: "magnification") ?? false) ? CGFloat(d?.double(forKey: "largesize") ?? 0) : base
        let side: Side = switch d?.string(forKey: "orientation") ?? "bottom" {
        case "left": .left
        case "right": .right
        default: .bottom
        }
        let band = max(base, large > 0 ? large : 64) + 24
        cache = (side, band, now)
        return (side, band)
    }

    static var side: Side { config.side }
    static var band: CGFloat { config.band }

    /// Точка (координаты Cocoa) в полосе Dock у края своего экрана.
    static func contains(_ m: NSPoint) -> Bool {
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) else { return false }
        let c = config, f = s.frame
        return switch c.side {
        case .left: m.x <= f.minX + c.band
        case .right: m.x >= f.maxX - c.band
        case .bottom: m.y <= f.minY + c.band
        }
    }

    /// Точка в координатах AX (начало в левом верхнем углу главного экрана) в полосе Dock.
    static func contains(ax p: CGPoint) -> Bool {
        guard let top = NSScreen.screens.first?.frame.maxY else { return false }
        return contains(NSPoint(x: p.x, y: top - p.y))
    }

    /// Элемент Dock под точкой: спрашиваем только процесс Dock, а не приложение под курсором.
    static func element(at p: CGPoint) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let pid = app.processIdentifier
        if dock?.pid != pid {
            let e = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(e, 0.15)
            dock = (pid, e)
        }
        guard let dock else { return nil }
        var e: AXUIElement?
        guard AXUIElementCopyElementAtPosition(dock.element, Float(p.x), Float(p.y), &e) == .success else { return nil }
        return e
    }
}
