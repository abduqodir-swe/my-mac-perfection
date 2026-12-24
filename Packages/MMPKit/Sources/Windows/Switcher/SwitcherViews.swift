import AppKit
import Core
import SwiftUI

/// Корень окна переключателя (окно — на весь экран, прозрачное; щелчок мимо — отмена).
struct SwitcherRootView: View {
    let model: SwitcherModel

    var body: some View {
        ZStack {
            Color.black.opacity(model.style == .carousel && model.visible ? 0.38 : 0.001)
                .animation(.easeOut(duration: model.visible ? 0.2 : 0.12), value: model.visible)
                .onTapGesture { model.onCancel() }
            switch model.style {
            case .row: RowSwitcher(model: model)
            case .island: IslandSwitcher(model: model)
            case .grid: GridSwitcher(model: model)
            case .carousel: CarouselSwitcher(model: model)
            }
        }
        .frame(width: model.size.width, height: model.size.height)
        .environment(\.colorScheme, .dark)
    }
}

/// Превью окна: снимок или (без снимка) иконка приложения на подложке.
struct WindowThumb: View {
    let item: SwitcherItem
    let image: NSImage?
    let size: CGSize
    var radius: CGFloat = SwitcherCard.thumbRadius
    var badge = true
    @Environment(\.themeStyle) private var style

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(style == .native ? Color.primary.opacity(0.08) : Color(white: 0.17))
                Image(nsImage: item.icon).resizable().frame(width: min(size.height * 0.5, 96), height: min(size.height * 0.5, 96))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if badge, image != nil {
                Image(nsImage: item.icon).resizable().frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .offset(x: 6, y: 6)
            }
        }
        .overlay(alignment: .topLeading) {
            if item.minimized || item.hidden || item.otherSpace {
                Image(systemName: item.minimized ? "arrow.down.right.and.arrow.up.left" : (item.hidden ? "eye.slash" : "rectangle.on.rectangle"))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.textPrimary)
                    .padding(5)
                    .background(Circle().fill(.black.opacity(0.6)))
                    .padding(5)
            }
        }
        .opacity(item.minimized || item.hidden ? 0.7 : 1)
    }
}

/// Карточка окна: превью и подпись; выбранная — нейтральная заливка и тонкое кольцо `accent`.
struct SwitcherCard: View {
    let model: SwitcherModel
    let index: Int
    let size: CGSize
    var titled = true

    /// Внутренний радиус превью + поля карточки = радиус карточки (углы концентричны).
    static let padding: CGFloat = 8
    static let radius: CGFloat = Radius.card
    static let thumbRadius: CGFloat = radius - padding
    /// Кольцо выбора — одной толщины во всех видах.
    static let ring: CGFloat = 2
    @Environment(\.themeStyle) private var style

    var body: some View {
        // Окно закрыли (W/Q) — список уже короче, а эта карточка ещё может перерисоваться.
        if let item = model.item(index) { card(item) }
    }

    private func card(_ item: SwitcherItem) -> some View {
        let on = index == model.selected
        return VStack(spacing: 7) {
            WindowThumb(item: item, image: model.thumbs[item.id], size: size)
            if titled {
                HStack(spacing: 5) {
                    Image(nsImage: item.icon).resizable().frame(width: 16, height: 16)
                    Text(item.label).font(Typo.caption).foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary).lineLimit(1)
                }
                .frame(width: size.width)
            }
        }
        .padding(Self.padding)
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(on ? Palette.fillStrong : .clear))
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(on ? style.accent : .clear, lineWidth: Self.ring))
        .contentShape(Rectangle())
        .onHover { if $0 { model.onHover(index) } }
        .onTapGesture { model.onClick(index) }
    }
}

/// Строка подсказок клавиш внизу панели: четыре, не больше. Esc и щелчок мимо и так отменяют.
struct SwitcherHints: View {
    var body: some View {
        HStack(spacing: Spacing.m) {
            hint("⇥", String(localized: "дальше")); hint("⇧⇥", String(localized: "назад")); hint("W", String(localized: "закрыть окно")); hint("Q", String(localized: "выйти"))
        }
        .fixedSize()
    }

    private func hint(_ k: String, _ t: String) -> some View {
        HStack(spacing: 5) {
            KeyHint(k)
            Text(t).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Размер превью по высоте `h` с пропорциями окна (слишком узкие и широкие — зажаты).
func thumbSize(_ item: SwitcherItem, height h: CGFloat) -> CGSize {
    CGSize(width: (h * min(max(item.aspect, 0.75), 1.9)).rounded(), height: h)
}

// MARK: - A. Ряд по центру

struct RowSwitcher: View {
    let model: SwitcherModel

    var body: some View {
        let h = min(140, model.size.height * 0.15)
        let rows = layoutRows(maxWidth: model.size.width * 0.86 - 40, h: h)
        VStack(spacing: Spacing.m) {
            if model.items.isEmpty {
                Text("Окон нет").font(Typo.body).foregroundStyle(Palette.textSecondary).padding(Spacing.xl)
            }
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { i in
                        if let it = model.item(i) { SwitcherCard(model: model, index: i, size: thumbSize(it, height: h)) }
                    }
                }
            }
            SwitcherHints().padding(.top, 2)
        }
        .padding(Spacing.l)
        .floatingSurface(radius: Radius.panel)
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.98)
        .panelLook()
    }

    /// Раскладка по строкам: окна идут подряд, пока помещаются по ширине.
    private func layoutRows(maxWidth: CGFloat, h: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [], row: [Int] = [], w: CGFloat = 0
        for i in model.items.indices {
            let iw = thumbSize(model.items[i], height: h).width + SwitcherCard.padding * 2 + 6
            if w + iw > maxWidth, !row.isEmpty { rows.append(row); row = []; w = 0 }
            row.append(i); w += iw
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - B. Остров из выреза

struct IslandSwitcher: View {
    let model: SwitcherModel

    var body: some View {
        let open = model.visible, n = model.notch
        let h: CGFloat = 92
        let content = model.items.indices.reduce(CGFloat(0)) { $0 + thumbSize(model.items[$1], height: h).width + 16 + 6 }
        let width = min(max(content + 40, 360), model.size.width * 0.72)
        let height = n.height + h + 16 + 12 + 46
        let size = open ? CGSize(width: width, height: height) : n.size
        ZStack(alignment: .top) {
            IslandShape(ear: open ? 14 : 3, bottom: open ? Radius.islandExpanded : 8)
                .fill(Palette.island)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(open ? 0.4 : 0), radius: 20, y: 8)
            VStack(spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.items.indices, id: \.self) { i in
                                if let it = model.item(i) {
                                    SwitcherCard(model: model, index: i, size: thumbSize(it, height: h), titled: false).id(i)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .onChange(of: model.selected) { _, s in withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { proxy.scrollTo(s, anchor: .center) } }
                    .onAppear { proxy.scrollTo(model.selected, anchor: .center) }
                }
                .frame(width: width - 28)
                if let it = model.current {
                    HStack(spacing: 6) {
                        Image(nsImage: it.icon).resizable().frame(width: 18, height: 18)
                        Text(it.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        if it.showsAppName {
                            Text(it.appName).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: width - 60)
                    .contentTransition(.opacity)
                } else {
                    Text("Окон нет").font(Typo.body).foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(.top, n.height + 8)
            .opacity(open ? 1 : 0)
            .blur(radius: open ? 0 : 6)
            .scaleEffect(open ? 1 : 0.92, anchor: .top)
            .animation(open ? .easeOut(duration: 0.2).delay(0.07) : .easeOut(duration: 0.08), value: open)
        }
        .frame(width: model.size.width, height: model.size.height, alignment: .top)
        .offset(x: n.midX - model.size.width / 2)
    }
}

// MARK: - C. Сетка по приложениям

struct GridSwitcher: View {
    let model: SwitcherModel

    var body: some View {
        let h = min(104, model.size.height * 0.11)
        let groups = model.groups
        VStack(alignment: .leading, spacing: Spacing.s) {
            if groups.isEmpty {
                Text("Окон нет").font(Typo.body).foregroundStyle(Palette.textSecondary).padding(Spacing.xl)
            }
            ForEach(visibleGroups(groups, h: h), id: \.self) { g in
                if let item = g.first.flatMap(model.item) {
                    let on = g.contains(model.selected)
                    HStack(alignment: .center, spacing: Spacing.m) {
                        VStack(spacing: 6) {
                            Image(nsImage: item.icon).resizable().frame(width: 40, height: 40)
                            Text(item.appName).font(Typo.caption).foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(width: 104)
                        HStack(spacing: 6) {
                            ForEach(visibleInRow(g, h: h), id: \.self) { i in
                                if let it = model.item(i) { SwitcherCard(model: model, index: i, size: thumbSize(it, height: h)) }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, Spacing.s)
                    .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(on ? Palette.fill : .clear))
                }
            }
            SwitcherHints().padding(.leading, Spacing.s)
        }
        .padding(Spacing.l)
        .fixedSize()
        .floatingSurface(radius: Radius.panel)
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.98)
        .panelLook()
    }
}

extension GridSwitcher {
    /// Строки, что помещаются по высоте, — окно списка вокруг выбранной.
    func visibleGroups(_ groups: [[Int]], h: CGFloat) -> [[Int]] {
        let fit = max(Int(model.size.height * 0.72 / (h + 48)), 1)
        guard groups.count > fit, let g = groups.firstIndex(where: { $0.contains(model.selected) }) else { return groups }
        let start = min(max(g - fit / 2, 0), groups.count - fit)
        return Array(groups[start..<(start + fit)])
    }

    /// Окна строки, что помещаются по ширине, — вокруг выбранного.
    func visibleInRow(_ g: [Int], h: CGFloat) -> [Int] {
        var widths = g.map { i in model.item(i).map { thumbSize($0, height: h).width + 22 } ?? 0 }
        let maxW = model.size.width * 0.8 - 160
        guard widths.reduce(0, +) > maxW else { return g }
        let center = g.firstIndex(of: model.selected) ?? 0
        var lo = center, hi = center, total = widths[center]
        while true {
            let canHi = hi + 1 < g.count && total + widths[hi + 1] <= maxW
            if canHi { hi += 1; total += widths[hi] }
            let canLo = lo > 0 && total + widths[lo - 1] <= maxW
            if canLo { lo -= 1; total += widths[lo] }
            if !canHi && !canLo { break }
        }
        widths.removeAll()
        return Array(g[lo...hi])
    }
}

// MARK: - D. Карусель

struct CarouselSwitcher: View {
    let model: SwitcherModel

    var body: some View {
        let hc = min(model.size.height * 0.4, 400)
        let sel = model.selected
        let selW = model.current.map { thumbSize($0, height: hc).width } ?? hc * 1.6
        ZStack {
            ForEach(model.items.indices, id: \.self) { i in
                let k = i - sel, a = abs(k)
                if a <= 4, let item = model.item(i) {
                    let s = thumbSize(item, height: hc)
                    let sign: CGFloat = k == 0 ? 0 : (k > 0 ? 1 : -1)
                    WindowThumb(item: item, image: model.thumbs[item.id], size: s, radius: Radius.card, badge: false)
                        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                            .strokeBorder(k == 0 ? Palette.accent : Palette.panelBorder, lineWidth: k == 0 ? SwitcherCard.ring : 1))
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
                        .rotation3DEffect(.degrees(Double(-sign) * 46), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                        .scaleEffect(k == 0 ? 1 : 0.7 - 0.06 * CGFloat(a - 1))
                        .offset(x: sign * (selW / 2 + hc * 0.3 + CGFloat(max(a - 1, 0)) * hc * 0.34))
                        .opacity(a == 4 ? 0 : (k == 0 ? 1 : 0.92 - 0.14 * CGFloat(a - 1)))
                        .zIndex(Double(-a))
                        .onHover { if $0 { model.onHover(i) } }
                        .onTapGesture { model.onClick(i) }
                }
            }
            if let it = model.current {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Image(nsImage: it.icon).resizable().frame(width: 30, height: 30)
                        Text(it.label).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    }
                    if it.showsAppName {
                        Text(it.appName).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(maxWidth: model.size.width * 0.6)
                .offset(y: hc / 2 + 48)
                .contentTransition(.opacity)
                .zIndex(10)
            } else {
                Text("Окон нет").font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
        }
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.9)
    }
}
