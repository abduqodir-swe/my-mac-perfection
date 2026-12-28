import AppKit
import Core
import SwiftUI

/// Вид карты раскладок у выреза — выбирается в настройках.
enum LayoutMapStyle: String, CaseIterable, Identifiable {
    case strip, mini, columns, fan
    var id: String { rawValue }

    var title: String {
        switch self {
        case .strip: String(localized: "Лента")
        case .mini: String(localized: "Мини-экран")
        case .columns: String(localized: "Колонки")
        case .fan: String(localized: "Веер")
        }
    }
}

/// Плитка карты: куда ставить окно и где она лежит (координаты окна карты, начало сверху слева).
struct MapTile: Identifiable {
    let target: LayoutTarget
    let rect: CGRect
    var id: String { target.id }
}

@Observable final class LayoutMapModel {
    nonisolated deinit {}
    var style: LayoutMapStyle = .columns
    var open = false
    /// Окно отпустили над плиткой — она вспыхивает.
    var dropped = false
    var tiles: [MapTile] = []
    var hovered: LayoutTarget?
    /// Вырез (или его заменитель) в координатах окна карты.
    var notch: CGRect = .zero
    /// Размер раскрытого тела острова.
    var body: CGSize = .zero
    /// Мини-экран (вид «Мини-экран») и доля, на которую указывает курсор.
    var mini: CGRect = .zero
    var miniUnit: CGRect?
    /// Подписи колонок (вид «Колонки»).
    var headers: [(text: String, rect: CGRect)] = []
    /// Строка с названием раскладки под курсором.
    var label: CGRect = .zero
}

/// Карта раскладок: тащишь окно к вырезу — остров раскрывается в карту, наводишь — на экране проступает зона,
/// отпускаешь — окно примагничивается. Окно карты мышь не ловит: попадание считаем сами по координатам курсора
/// (во время перетаскивания события мыши достаются перетаскиваемому окну).
final class LayoutMap {
    nonisolated deinit {}
    static let shared = LayoutMap()
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("map.enabled")
    static let styleKey = ModuleDefaults(moduleID: "windows").key("map.style")
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var style: LayoutMapStyle {
        LayoutMapStyle(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .columns
    }

    static let size = CGSize(width: 760, height: 380)
    /// Подсветка плитки под курсором: короткая пружина без перелёта — карту открывают десятки раз в день.
    static var hoverMotion: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.18, dampingFraction: 0.9)
    }
    static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)

    let model = LayoutMapModel()
    private var panel: NSPanel?
    /// Рамка окна карты в координатах AX (сверху слева от главного экрана).
    private var frameAX: CGRect = .zero
    private(set) var screen: NSScreen?
    private(set) var isOpen = false
    private var previewWork: [DispatchWorkItem] = []

    // MARK: Геометрия

    /// Вырез экрана в координатах Cocoa (на внешнем мониторе — нарисованный островом).
    static func notch(of s: NSScreen) -> (rect: NSRect, real: Bool) { s.islandNotch }

    private static var primaryTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    /// Курсор (AX) в зоне вызова: полоса менюбара над вырезом и чуть вокруг.
    static func triggers(_ p: CGPoint, on s: NSScreen) -> Bool {
        let n = notch(of: s).rect
        let top = primaryTop - s.frame.maxY
        let y = p.y - top
        let side: CGFloat = 40
        return y >= -1 && y <= n.height + 2 && p.x >= n.minX - side && p.x <= n.maxX + side
    }

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - frameAX.minX, y: p.y - frameAX.minY) }

    /// Курсор ещё над картой (с запасом) — карта остаётся открытой.
    func keeps(_ p: CGPoint) -> Bool {
        guard isOpen else { return false }
        let l = local(p)
        let w = Self.size.width
        let area: CGRect
        if model.style == .fan {
            let all = model.tiles.reduce(model.notch) { $0.union($1.rect) }
            area = all.insetBy(dx: -36, dy: -30)
        } else {
            area = CGRect(x: w / 2 - model.body.width / 2, y: 0, width: model.body.width, height: model.body.height)
                .insetBy(dx: -36, dy: -34)
        }
        return area.contains(l) && l.y >= -2
    }

    /// Плитка под курсором (с запасом в полпромежутка; у веера — ближайшая).
    func hover(_ p: CGPoint) -> LayoutTarget? {
        let l = local(p)
        var t: LayoutTarget?
        var unit: CGRect?
        switch model.style {
        case .fan:
            let near = model.tiles.min { hypot($0.rect.midX - l.x, $0.rect.midY - l.y) < hypot($1.rect.midX - l.x, $1.rect.midY - l.y) }
            if let near, hypot(near.rect.midX - l.x, near.rect.midY - l.y) < 46 { t = near.target }
        case .mini where model.mini.insetBy(dx: -4, dy: -4).contains(l):
            let u = (l.x - model.mini.minX) / model.mini.width, v = (l.y - model.mini.minY) / model.mini.height
            let col = u < 1.0 / 3 ? 0 : (u > 2.0 / 3 ? 2 : 1), row = v < 1.0 / 3 ? 0 : (v > 2.0 / 3 ? 2 : 1)
            let grid: [[WindowLayout]] = [[.topLeft, .topHalf, .topRight], [.leftHalf, .maximize, .rightHalf], [.bottomLeft, .bottomHalf, .bottomRight]]
            t = .preset(grid[row][col])
            unit = t?.unit
        default:
            t = model.tiles.first { $0.rect.insetBy(dx: -4, dy: -4).contains(l) }?.target
        }
        if t != model.hovered || unit != model.miniUnit {
            withAnimation(LayoutMap.hoverMotion) {
                model.hovered = t
                model.miniUnit = unit
            }
        }
        return t
    }

    // MARK: Открыть и закрыть

    func open(on s: NSScreen, style: LayoutMapStyle = LayoutMap.style) {
        previewWork.forEach { $0.cancel() }
        previewWork = []
        screen = s
        let (n, _) = Self.notch(of: s)
        let size = Self.size
        let frame = NSRect(x: n.midX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height)
        frameAX = CGRect(x: frame.minX, y: Self.primaryTop - frame.maxY, width: size.width, height: size.height)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(frame, display: false)

        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            model.open = false
            model.dropped = false
            model.hovered = nil
            model.miniUnit = nil
            model.style = style
            model.notch = CGRect(x: size.width / 2 - n.width / 2, y: 0, width: n.width, height: n.height)
            let v = s.visibleFrame
            Self.layout(model, aspect: v.width / max(v.height, 1), customs: CustomZones.all)
        }
        panel.orderFrontRegardless()
        isOpen = true
        DispatchQueue.main.async { [weak self] in
            withAnimation(Springs.island) { self?.model.open = true }
        }
    }

    func close(dropped: Bool = false) {
        guard isOpen else { return }
        isOpen = false
        let shrink: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            withAnimation(Springs.island) {
                self.model.open = false
                self.model.hovered = nil
                self.model.miniUnit = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.isOpen else { return }
                self.panel?.orderOut(nil)
            }
        }
        if dropped {
            withAnimation(.easeOut(duration: 0.1)) { model.dropped = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: shrink)
        } else {
            shrink()
        }
    }

    /// Показ из настроек: карта раскрывается у выреза, курсор как будто пробегает по плиткам.
    func preview(_ style: LayoutMapStyle) {
        let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
        guard let s else { return }
        open(on: s, style: style)
        let picks = Array(model.tiles.prefix(5))
        var work: [DispatchWorkItem] = []
        for (i, tile) in picks.enumerated() {
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                withAnimation(LayoutMap.hoverMotion) {
                    self.model.hovered = tile.target
                    self.model.miniUnit = style == .mini ? tile.target.unit : nil
                }
            }
            work.append(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(i) * 0.45, execute: w)
        }
        if style == .mini {
            for (i, l) in [WindowLayout.leftHalf, .topRight, .maximize, .bottomHalf].enumerated() {
                let w = DispatchWorkItem { [weak self] in
                    withAnimation(LayoutMap.hoverMotion) {
                        self?.model.hovered = .preset(l)
                        self?.model.miniUnit = LayoutTarget.preset(l).unit
                    }
                }
                work.append(w)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(picks.count + i) * 0.45, execute: w)
            }
        }
        let end = DispatchWorkItem { [weak self] in self?.close(dropped: true) }
        work.append(end)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 + Double(work.count) * 0.45, execute: end)
        previewWork = work
    }

    /// Самопроверка: навести на плитку по номеру.
    func debugHover(_ i: Int) {
        if model.style == .mini, i >= 100 {
            // 100...108 — точка мини-экрана по сетке 3×3
            let k = i - 100, r = model.mini
            _ = hover(CGPoint(x: frameAX.minX + r.minX + r.width * (CGFloat(k % 3) + 0.5) / 3,
                              y: frameAX.minY + r.minY + r.height * (CGFloat(k / 3) + 0.5) / 3))
            return
        }
        guard model.tiles.indices.contains(i) else { return }
        let r = model.tiles[i].rect
        _ = hover(CGPoint(x: frameAX.minX + r.midX, y: frameAX.minY + r.midY))
    }

    var debugWindowNumber: Int { panel?.windowNumber ?? 0 }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = Self.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: LayoutMapView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }

    // MARK: Раскладка плиток

    static let tile = CGSize(width: 46, height: 30)
    static let gap: CGFloat = 8
    static let labelHeight: CGFloat = 18

    /// Считает плитки, тело острова и подписи для выбранного вида.
    static func layout(_ m: LayoutMapModel, aspect: CGFloat, customs: [CustomZone]) {
        let W = size.width, cx = W / 2
        let nh = m.notch.height, nw = m.notch.width
        let mine = customs.prefix(8).map(LayoutTarget.custom)
        m.headers = []
        m.mini = .zero
        switch m.style {
        case .strip:
            let presets: [WindowLayout] = [.leftHalf, .rightHalf, .topLeft, .topRight, .bottomLeft, .bottomRight,
                                           .leftThird, .centerThird, .rightThird, .maximize]
            let all = presets.map(LayoutTarget.preset) + mine.prefix(6)
            let extra: CGFloat = mine.isEmpty ? 0 : 10
            let n = CGFloat(all.count)
            // Окно карты не шире `size`: при 3+ своих зонах плитки и промежутки сужаем, иначе лента вылезает за края.
            var tw = tile.width, gp = gap
            if n * (tw + gp) - gp + extra + 2 * 22 + 28 > W {
                gp = 4
                tw = ((W - 2 * 22 - 28 - extra - (n - 1) * gp) / n).rounded(.down)
            }
            let rowW = n * (tw + gp) - gp + extra
            let y = nh + 12
            var x = cx - rowW / 2
            m.tiles = all.enumerated().map { i, t in
                if i == presets.count { x += 10 }
                defer { x += tw + gp }
                return MapTile(target: t, rect: CGRect(x: x, y: y, width: tw, height: tile.height))
            }
            m.label = CGRect(x: cx - 200, y: y + tile.height + 6, width: 400, height: labelHeight)
            m.body = CGSize(width: max(rowW + 2 * 22 + 28, nw + 140), height: m.label.maxY + 10)

        case .columns:
            var groups: [(String, [LayoutTarget])] = [
                ("½", [.leftHalf, .rightHalf, .topHalf, .bottomHalf].map(LayoutTarget.preset)),
                ("¼", [.topLeft, .topRight, .bottomLeft, .bottomRight].map(LayoutTarget.preset)),
                ("⅓", [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds].map(LayoutTarget.preset)),
                (String(localized: "Весь"), [.maximize, .center].map(LayoutTarget.preset)),
            ]
            if !mine.isEmpty { groups.append((String(localized: "Мои"), Array(mine))) }
            let stepX = tile.width + 6, stepY = tile.height + 6, groupGap: CGFloat = 20
            let widths = groups.map { CGFloat(($0.1.count + 1) / 2) * stepX - 6 }
            let total = widths.reduce(0, +) + groupGap * CGFloat(groups.count - 1)
            let y0 = nh + 8
            var x = cx - total / 2
            var tiles: [MapTile] = []
            for (g, w) in zip(groups, widths) {
                let cols = (g.1.count + 1) / 2
                m.headers.append((g.0, CGRect(x: x, y: y0, width: w, height: 16)))
                for (i, t) in g.1.enumerated() {
                    let r = i / cols, c = i % cols
                    tiles.append(MapTile(target: t, rect: CGRect(x: x + CGFloat(c) * stepX, y: y0 + 20 + CGFloat(r) * stepY,
                                                                 width: tile.width, height: tile.height)))
                }
                x += w + groupGap
            }
            m.tiles = tiles
            m.label = CGRect(x: cx - 200, y: y0 + 20 + 2 * stepY, width: 400, height: labelHeight)
            m.body = CGSize(width: max(total + 2 * 24 + 28, nw + 140), height: m.label.maxY + 10)

        case .mini:
            let h: CGFloat = 108, w = (h * min(max(aspect, 1.2), 2.4)).rounded()
            let perCol = 3, cols = (mine.count + perCol - 1) / perCol
            let side = cols == 0 ? 0 : CGFloat(cols) * (tile.width + 6) - 6 + 16
            let total = w + side
            let y0 = nh + 10
            m.mini = CGRect(x: cx - total / 2, y: y0, width: w, height: h)
            m.tiles = mine.enumerated().map { i, t in
                let c = i / perCol, r = i % perCol
                return MapTile(target: t, rect: CGRect(x: m.mini.maxX + 16 + CGFloat(c) * (tile.width + 6),
                                                       y: y0 + CGFloat(r) * (tile.height + 9), width: tile.width, height: tile.height))
            }
            m.label = CGRect(x: cx - 200, y: m.mini.maxY + 6, width: 400, height: labelHeight)
            m.body = CGSize(width: max(total + 2 * 24 + 28, nw + 140), height: m.label.maxY + 10)

        case .fan:
            // Кольца плиток вокруг выреза: ближнее — половины, четверти и весь экран; дальнее — трети; третье — свои.
            let center = CGPoint(x: cx, y: nh * 0.4)
            let fanTile = CGSize(width: 54, height: 36)
            let rings: [(CGFloat, [LayoutTarget])] = [
                (150, [.leftHalf, .topLeft, .bottomLeft, .maximize, .bottomRight, .topRight, .rightHalf].map(LayoutTarget.preset)),
                (232, [.leftThird, .leftTwoThirds, .topHalf, .centerThird, .bottomHalf, .rightTwoThirds, .rightThird].map(LayoutTarget.preset)),
                (312, Array(mine.prefix(7))),
            ]
            var tiles: [MapTile] = []
            for (radius, targets) in rings where !targets.isEmpty {
                let n = targets.count
                let spread: CGFloat = n == 1 ? 0 : min(150, CGFloat(n - 1) * 25)
                for (i, t) in targets.enumerated() {
                    let deg = n == 1 ? 90 : 90 + spread / 2 - spread * CGFloat(i) / CGFloat(n - 1)
                    let a = deg * .pi / 180
                    let p = CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a) * 0.82)
                    tiles.append(MapTile(target: t, rect: CGRect(x: p.x - fanTile.width / 2, y: p.y - fanTile.height / 2,
                                                                 width: fanTile.width, height: fanTile.height)))
                }
            }
            m.tiles = tiles
            let bottom = tiles.map(\.rect.maxY).max() ?? nh
            m.label = CGRect(x: cx - 200, y: bottom + 10, width: 400, height: 24)
            m.body = CGSize(width: nw + 44, height: nh + 6)
        }
    }
}

// MARK: - Вид

struct LayoutMapView: View {
    let model: LayoutMapModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if model.style == .fan {
                FanMapView(model: model)
            } else {
                IslandMapView(model: model)
            }
        }
        .frame(width: LayoutMap.size.width, height: LayoutMap.size.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}

/// Лента, мини-экран и колонки: остров раскрывается из выреза, внутри — плитки.
struct IslandMapView: View {
    let model: LayoutMapModel

    var body: some View {
        let open = model.open
        let size = open ? model.body : CGSize(width: model.notch.width, height: model.notch.height)
        ZStack(alignment: .topLeading) {
            IslandShape(ear: open ? 14 : 3, bottom: open ? Radius.islandExpanded : 8)
                .fill(Palette.island)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(open ? 0.35 : 0), radius: 18, y: 8)
                .offset(x: LayoutMap.size.width / 2 - size.width / 2)
            ZStack(alignment: .topLeading) {
                ForEach(model.headers, id: \.text) { h in
                    Text(h.text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                        .frame(width: h.rect.width, height: h.rect.height)
                        .offset(x: h.rect.minX, y: h.rect.minY)
                }
                if model.style == .mini { MiniScreenView(model: model) }
                ForEach(model.tiles) { t in
                    MapTileView(target: t.target, hovered: model.hovered == t.target, dropped: model.dropped)
                        .frame(width: t.rect.width, height: t.rect.height)
                        .offset(x: t.rect.minX, y: t.rect.minY)
                }
                MapLabel(model: model)
            }
            .opacity(open ? 1 : 0)
            .blur(radius: open ? 0 : 6)
            .scaleEffect(open ? 1 : 0.92, anchor: .top)
            .animation(open ? .easeOut(duration: 0.2).delay(0.08) : .easeOut(duration: 0.08), value: open)
        }
    }
}

/// Плитка: значок доли экрана; под курсором — акцентная заливка, кольцо и чуть крупнее.
struct MapTileView: View {
    let target: LayoutTarget
    let hovered: Bool
    var dropped = false
    var bubble = false

    var body: some View {
        let tint = Palette.accent
        // Поля плитки + радиус значка (3) = радиус плитки: углы концентричны.
        let shape = RoundedRectangle(cornerRadius: bubble ? 10 : 8, style: .continuous)
        ZoneGlyph(unit: target.unit, active: hovered, tint: tint)
            .padding(.horizontal, bubble ? 9 : 6)
            .padding(.vertical, bubble ? 7 : 5)
            .background(shape.fill(bubble ? Palette.island : Color.clear))
            .background(shape.fill(hovered ? tint.opacity(dropped ? 0.45 : 0.2) : Color.white.opacity(bubble ? 0.1 : 0.06)))
            .overlay(shape.strokeBorder(hovered ? tint : Color.white.opacity(bubble ? 0.12 : 0), lineWidth: 1.5))
            .scaleEffect(hovered ? 1.06 : 1)
    }
}

/// Название раскладки под курсором.
struct MapLabel: View {
    let model: LayoutMapModel

    var body: some View {
        Text(model.hovered?.title ?? " ")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .contentTransition(.opacity)
            .frame(width: model.label.width, height: model.label.height)
            .offset(x: model.label.minX, y: model.label.minY)
            .animation(.easeOut(duration: 0.12), value: model.hovered)
    }
}

/// Уменьшенный экран: курсор указывает место — подсвечивается доля, которую займёт окно.
struct MiniScreenView: View {
    let model: LayoutMapModel

    var body: some View {
        let r = model.mini, tint = Palette.accent
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06))
            Path { p in
                for i in 1...2 {
                    let x = r.width * CGFloat(i) / 3, y = r.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: 4)); p.addLine(to: CGPoint(x: x, y: r.height - 4))
                    p.move(to: CGPoint(x: 4, y: y)); p.addLine(to: CGPoint(x: r.width - 4, y: y))
                }
            }
            .stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if let u = model.miniUnit {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tint.opacity(model.dropped ? 0.6 : 0.35))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(tint, lineWidth: 1.5))
                    .frame(width: u.width * (r.width - 8), height: u.height * (r.height - 8))
                    .offset(x: 4 + u.minX * (r.width - 8), y: 4 + u.minY * (r.height - 8))
            }
            RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
        }
        .frame(width: r.width, height: r.height)
        .offset(x: r.minX, y: r.minY)
    }
}

/// Веер: остров чуть набухает, а плитки разлетаются из выреза дугами.
struct FanMapView: View {
    let model: LayoutMapModel

    var body: some View {
        let open = model.open, n = model.notch
        let size = open ? model.body : n.size
        let origin = CGPoint(x: n.midX, y: n.maxY)
        ZStack(alignment: .topLeading) {
            IslandShape(ear: open ? 8 : 3, bottom: open ? 14 : 8)
                .fill(Palette.island)
                .frame(width: size.width, height: size.height)
                .offset(x: LayoutMap.size.width / 2 - size.width / 2)
            ForEach(Array(model.tiles.enumerated()), id: \.element.id) { i, t in
                let r = t.rect
                MapTileView(target: t.target, hovered: model.hovered == t.target, dropped: model.dropped, bubble: true)
                    .frame(width: r.width, height: r.height)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .scaleEffect(open ? 1 : 0.5)
                    .opacity(open ? 1 : 0)
                    .offset(x: open ? r.minX : origin.x - r.width / 2, y: open ? r.minY : origin.y - r.height / 2)
                    // Плитки вылетают из выреза почти разом (задержка на всю дугу ≈ 0,1 с), уходят быстрее, чем пришли.
                    .animation(open ? Springs.island.delay(Double(i) * 0.008) : .easeOut(duration: 0.12), value: open)
            }
            labelBubble
        }
    }

    /// Название — в чёрной капсуле под веером.
    private var labelBubble: some View {
        let title = model.hovered?.title
        return Text(title ?? " ")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(Capsule().fill(Palette.island).shadow(color: .black.opacity(0.3), radius: 6, y: 3))
            .opacity(title == nil || !model.open ? 0 : 1)
            .frame(width: model.label.width, height: model.label.height)
            .offset(x: model.label.minX, y: model.label.minY)
            .animation(.easeOut(duration: 0.12), value: title)
    }
}
