import AppKit
import ApplicationServices
import Core
import SwiftUI
import os

/// Прилипание окон: тащишь окно за заголовок к краю экрана — проступает зона будущего места
/// (половина, четверть в углу, весь экран у верхнего края), между зонами она перетекает пружиной;
/// отпустил — окно примагничивается. С ⌥ — не прилипает.
final class Snapping {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("snap.enabled")
    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    private let log: Logger
    private let overlay = SnapOverlay()
    /// Окно под курсором при нажатии и его рамка.
    private var candidate: (window: AXUIElement, frame: CGRect, mouse: CGPoint)?
    /// Окно действительно едет за мышью.
    private var dragging = false
    private var zone: WindowLayout?
    /// Карта раскладок у выреза и плитка под курсором.
    private let map = LayoutMap.shared
    private var mapTarget: LayoutTarget?
    private var lastCheck: TimeInterval = 0

    init(log: Logger) { self.log = log }

    /// Встроенное прилипание macOS (с 15-й версии, включено по умолчанию): рисует свою рамку у края
    /// и само двигает окно своей анимацией — вместе с нашим получаются две рамки и двойная анимация.
    /// Включённые встроенные мозаики macOS (Рабочий стол и Dock → Окна); нет ключа — включено.
    static var systemTilingOn: [String] {
        let d = UserDefaults(suiteName: "com.apple.WindowManager")
        let all = [("EnableTilingByEdgeDrag", String(localized: "«Перетаскивать окна к краям экрана для расположения мозаикой»")),
                   ("EnableTopTilingByEdgeDrag", String(localized: "«Перетаскивать окна к строке меню для заполнения экрана»")),
                   ("EnableTilingOptionAccelerator", String(localized: "«Удерживать клавишу Option при перетаскивании окон для расположения мозаикой»"))]
        return all.filter { d?.object(forKey: $0.0) as? Bool ?? true }.map(\.1)
    }

    static var systemTilingEnabled: Bool { !systemTilingOn.isEmpty }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // Вызовы из наблюдателя мыши на главной очереди: событие уже ушло приложению, мы его не задерживаем.

    /// Окно под курсором при нажатии — из оконного сервера, без AX: большинство нажатий — не перетаскивание.
    private var pressed: (id: CGWindowID, pid: pid_t, bounds: CGRect, mouse: CGPoint)?

    func mouseDown(at p: CGPoint, flags: CGEventFlags) {
        candidate = nil
        pressed = nil
        dragging = false
        zone = nil
        guard isEnabled, !flags.contains(.maskAlternate) else { return }
        // Окно ещё едет после прилипания или раскладки — его надо остановить сразу, тут без AX не обойтись.
        if WindowMotion.anyRunning {
            grab(at: p)
            return
        }
        // Список окон, если он только что снят для зелёной кнопки, берём тот же.
        guard let w = WindowList.topWindow(at: p, maxAge: 0.05) else { return }
        pressed = (w.id, w.pid, w.rect, p)
    }

    /// AX-окно под курсором — кандидат на прилипание (прежний путь: окно взяли, пока оно едет).
    private func grab(at p: CGPoint) {
        guard let w = Self.axWindow(at: p), let f = AX.frame(w) else { return }
        // Окно взяли, пока оно ещё едет после прилипания или раскладки, — останавливаем движение.
        WindowMotion.cancel(w)
        candidate = (w, f, p)
    }

    /// Обычное окно под точкой. Что именно под курсором, не важно (в Chrome и Electron заголовки нестандартные):
    /// прилипание включится, только если окно поедет за мышью, не меняя размера.
    private static func axWindow(at p: CGPoint) -> AXUIElement? {
        guard let e = AX.element(at: p) else { return nil }
        let role = AX.string(e, kAXRoleAttribute)
        guard let w = role == kAXWindowRole ? e : AX.element(e, kAXWindowAttribute),
              AX.string(w, kAXSubroleAttribute) == kAXStandardWindowSubrole else { return nil }
        return w
    }

    func mouseDragged(at p: CGPoint, flags: CGEventFlags) {
        if candidate == nil, pressed != nil {
            pressedDragged(at: p, flags: flags)
            return
        }
        guard let candidate else { return }
        if flags.contains(.maskAlternate) { hideZone(); closeMap(); return }
        // AX дорогой — не чаще 40 раз в секунду.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCheck > 0.025 else { return }
        lastCheck = now
        if !dragging {
            guard hypot(p.x - candidate.mouse.x, p.y - candidate.mouse.y) > 6,
                  let f = AX.frame(candidate.window),
                  abs(f.minX - candidate.frame.minX) > 2 || abs(f.minY - candidate.frame.minY) > 2,
                  // Растягивание за левый или верхний край тоже двигает начало окна — его не трогаем.
                  abs(f.width - candidate.frame.width) < 2, abs(f.height - candidate.frame.height) < 2 else { return }
            dragging = true
        }
        update(zoneAt: p)
    }

    /// Мышь тащат, а AX-окна ещё нет: смотрим рамку окна в оконном сервере. AX спрашиваем,
    /// только когда окно действительно поехало за мышью, не меняя размера.
    private func pressedDragged(at p: CGPoint, flags: CGEventFlags) {
        guard let pr = pressed, !flags.contains(.maskAlternate) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCheck > 0.025 else { return }
        lastCheck = now
        guard hypot(p.x - pr.mouse.x, p.y - pr.mouse.y) > 6 else { return }
        guard let b = WindowList.bounds(of: pr.id) else { pressed = nil; return }
        guard abs(b.minX - pr.bounds.minX) > 2 || abs(b.minY - pr.bounds.minY) > 2,
              // Растягивание за левый или верхний край тоже двигает начало окна — его не трогаем.
              abs(b.width - pr.bounds.width) < 2, abs(b.height - pr.bounds.height) < 2 else { return }
        // Окно едет — теперь берём его через AX: под курсором (заголовок едет вместе с мышью),
        // иначе — среди окон приложения по номеру. Не нашли — попробуем на следующем сдвиге.
        let byPoint = Self.axWindow(at: p).flatMap { w -> AXUIElement? in
            (WindowCatalog.axWindowID(w) ?? pr.id) == pr.id ? w : nil
        }
        guard let w = byPoint ?? AX.windows(of: pr.pid).first(where: {
            WindowCatalog.axWindowID($0) == pr.id && AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole
        }) else { return }
        pressed = nil
        candidate = (w, pr.bounds, pr.mouse)
        dragging = true
        update(zoneAt: p)
    }

    func mouseUp(at p: CGPoint) {
        defer { candidate = nil; pressed = nil; dragging = false }
        if map.isOpen {
            let target = mapTarget
            mapTarget = nil
            map.close(dropped: target != nil)
            guard dragging, let target, let candidate, let f = AX.frame(candidate.window),
                  let (_, v) = Self.screen(at: p) else { overlay.hide(); return }
            dropFromMap(candidate.window, frame: f, original: candidate.frame, target: target, visible: v)
            return
        }
        // Последние сдвиги могли пропасть в ограничении частоты — зону на отпускании считаем заново по месту мыши.
        // У выреза (карта раскладок) зону не трогаем: там решает карта.
        if dragging, let (screen, v) = Self.screen(at: p), !(LayoutMap.isEnabled && LayoutMap.triggers(p, on: screen)) {
            let fresh = Self.zone(at: p, screen: screen)
            if fresh != zone {
                zone = fresh
                if let fresh { overlay.show(fresh.rect(in: v, current: candidate?.frame ?? v), on: screen) }
            }
        }
        guard dragging, let zone, let candidate, let f = AX.frame(candidate.window) else { hideZone(); return }
        let target = overlay.zoneRect
        overlay.snap()
        self.zone = nil
        LayoutEngine.shared.remember(candidate.window, candidate.frame)
        // Сразу — размер и положение по второй оси; анимируется только движение к краю, по одной линии.
        let v = AX.visibleFrame(containing: target) ?? target
        let (start, back) = Self.magnetPath(for: zone, from: f.origin, to: target, visible: v)
        MagnetMove.run(candidate.window, size: target.size, from: start, to: target.origin, back: back,
                       done: LayoutEngine.shared.track(candidate.window, target))
        DispatchQueue.main.asyncAfter(deadline: .now() + SnapStyle.current.hapticDelay) { Haptics.tap() }
        log.info("Окна: прилипание \(zone.rawValue, privacy: .public)")
    }

    /// Окно отпустили над плиткой карты: размер — сразу, затем магнит по прямой к месту.
    private func dropFromMap(_ w: AXUIElement, frame f: CGRect, original: CGRect, target: LayoutTarget, visible v: CGRect) {
        let rect = target.rect(in: v, current: original)
        overlay.snap()
        LayoutEngine.shared.remember(w, original)
        let start = CGPoint(x: min(max(f.minX, v.minX), v.maxX - rect.width),
                            y: min(max(f.minY, v.minY), v.maxY - rect.height))
        let d = CGVector(dx: rect.minX - start.x, dy: rect.minY - start.y)
        let len = hypot(d.dx, d.dy)
        let back = len > 1 ? CGVector(dx: -d.dx / len * 31, dy: -d.dy / len * 31) : CGVector(dx: 0, dy: 31)
        MagnetMove.run(w, size: rect.size, from: start, to: rect.origin, back: back, done: LayoutEngine.shared.track(w, rect))
        DispatchQueue.main.asyncAfter(deadline: .now() + SnapStyle.current.hapticDelay) { Haptics.tap() }
        log.info("Окна: с карты \(target.id, privacy: .public)")
    }

    private func closeMap() {
        guard map.isOpen else { return }
        map.close()
        mapTarget = nil
    }

    func debugZone(_ name: String) {
        guard let l = WindowLayout(rawValue: name), let screen = NSScreen.main, let primary = NSScreen.screens.first else {
            overlay.hide(); return
        }
        let v = screen.visibleFrame
        let ax = CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height)
        overlay.show(l.rect(in: ax, current: ax), on: screen)
    }

    /// Путь магнита: окно сразу встаёт по второй оси (для боков и углов — по вертикали, для верха — по горизонтали),
    /// а движется только к краю, по одной оси. Старт зажат в пределах экрана: окно, частично ушедшее за край,
    /// начинает с самого края, целиком на виду (иначе отход назад уходит за экран и его не видно).
    /// Отход — всегда от края внутрь экрана на 31 pt, затем щелчок к краю.
    static func magnetPath(for zone: WindowLayout, from origin: CGPoint, to target: CGRect, visible v: CGRect)
        -> (start: CGPoint, back: CGVector) {
        let toRight: Set<WindowLayout> = [.rightHalf, .topRight, .bottomRight, .rightThird, .rightTwoThirds]
        let horizontal = zone != .maximize && zone != .topHalf && zone != .bottomHalf
        if horizontal {
            let x = min(max(origin.x, v.minX), v.maxX - target.width)
            return (CGPoint(x: x, y: target.minY), CGVector(dx: toRight.contains(zone) ? -31 : 31, dy: 0))
        } else {
            let y = min(max(origin.y, v.minY), v.maxY - target.height)
            return (CGPoint(x: target.minX, y: y), CGVector(dx: 0, dy: zone == .bottomHalf ? -31 : 31))
        }
    }

    // MARK: Зоны

    private func update(zoneAt p: CGPoint) {
        guard let (screen, v) = Self.screen(at: p) else { return }
        // Карта у выреза: пока курсор над ней, края экрана не работают.
        if LayoutMap.isEnabled {
            if map.isOpen {
                if map.keeps(p) {
                    let t = map.hover(p)
                    if t != mapTarget {
                        mapTarget = t
                        if let t {
                            overlay.show(t.rect(in: v, current: candidate?.frame ?? v), on: screen)
                            Haptics.tap()
                        } else {
                            overlay.hide()
                        }
                    }
                    return
                }
                closeMap()
                overlay.hide()
            } else if LayoutMap.triggers(p, on: screen) {
                zone = nil
                overlay.hide()
                map.open(on: screen)
                Haptics.tap()
                return
            }
        }
        let next = Self.zone(at: p, screen: screen)
        guard next != zone else { return }
        zone = next
        if let next {
            let rect = next.rect(in: v, current: candidate?.frame ?? v)
            overlay.show(rect, on: screen)
            Haptics.tap()
        } else {
            overlay.hide()
        }
    }

    private func hideZone() {
        zone = nil
        overlay.hide()
    }

    /// Экран под точкой (AX) и его видимая область в координатах AX.
    private static func screen(at p: CGPoint) -> (NSScreen, CGRect)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoa = CGPoint(x: p.x, y: primary.frame.maxY - p.y)
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(cocoa, $0.frame, false) }) else { return nil }
        let v = s.visibleFrame
        return (s, CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height))
    }

    /// Зона по положению курсора у краёв экрана: углы — четверти, бока — половины, верх — весь экран.
    private static func zone(at p: CGPoint, screen: NSScreen) -> WindowLayout? {
        guard let primary = NSScreen.screens.first else { return nil }
        let f = screen.frame
        let top = primary.frame.maxY - f.maxY, left = f.minX
        let x = p.x - left, y = p.y - top, w = f.width, h = f.height
        let edge: CGFloat = 4, corner: CGFloat = 70
        let atLeft = x <= edge, atRight = x >= w - edge - 1
        let atTop = y <= edge + 1, atBottom = y >= h - edge - 1
        if (atLeft && y < corner) || (atTop && x < corner) { return .topLeft }
        if (atRight && y < corner) || (atTop && x > w - corner) { return .topRight }
        if (atLeft && y > h - corner) || (atBottom && x < corner) { return .bottomLeft }
        if (atRight && y > h - corner) || (atBottom && x > w - corner) { return .bottomRight }
        if atLeft { return .leftHalf }
        if atRight { return .rightHalf }
        if atTop { return .maximize }
        return nil
    }
}

// MARK: - Зона на экране

@Observable final class SnapZoneModel {
    nonisolated deinit {}
    /// Рамка зоны в координатах окна-подложки (SwiftUI, начало сверху слева).
    var rect: CGRect = .zero
    var visible = false
    /// Миг прилипания: зона вспыхивает и гаснет.
    var snapped = false
}

/// Прозрачное окно на весь экран поверх обычных окон: рисует зону будущего места.
final class SnapOverlay {
    nonisolated deinit {}
    private var panel: NSPanel?
    private let model = SnapZoneModel()
    private var screenFrame: CGRect = .zero
    private(set) var zoneRect: CGRect = .zero

    func show(_ axRect: CGRect, on screen: NSScreen) {
        zoneRect = axRect
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if screen.frame != screenFrame {
            screenFrame = screen.frame
            panel.setFrame(screen.frame, display: true)
        }
        // Из координат AX (сверху слева от главного экрана) — в координаты окна (сверху слева этого экрана).
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let local = CGRect(x: axRect.minX - screen.frame.minX, y: axRect.minY - (primaryTop - screen.frame.maxY),
                           width: axRect.width, height: axRect.height).insetBy(dx: 6, dy: 6)
        let appearing = !model.visible
        if appearing {
            // Появляется из центра будущей зоны, а не из прошлой.
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                model.rect = local.insetBy(dx: local.width * 0.04, dy: local.height * 0.04)
                model.snapped = false
            }
        }
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            model.rect = local
            model.visible = true
        }
    }

    func hide() {
        withAnimation(.easeOut(duration: 0.15)) { model.visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
        }
    }

    /// Окно отпустили: зона коротко вспыхивает и гаснет, пока окно примагничивается.
    func snap() {
        withAnimation(.easeOut(duration: 0.12)) { model.snapped = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in self?.hide() }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: SnapZoneView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}

struct SnapZoneView: View {
    let model: SnapZoneModel

    var body: some View {
        let tint = ModuleColor.windows.color
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack(alignment: .topLeading) {
            Color.clear
            shape
                .fill(tint.opacity(model.snapped ? 0.32 : 0.16))
                .overlay(shape.strokeBorder(tint.opacity(model.snapped ? 0.95 : 0.6), lineWidth: 2))
                .background(shape.fill(.ultraThinMaterial).opacity(0.5))
                .frame(width: max(model.rect.width, 1), height: max(model.rect.height, 1))
                .offset(x: model.rect.minX, y: model.rect.minY)
                .opacity(model.visible ? 1 : 0)
                .scaleEffect(model.visible ? 1 : 0.97)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}
