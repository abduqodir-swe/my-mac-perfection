import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Полка в острове: плитки файлов, вытаскиваются в любое окно. Пока над островом тянут файл —
/// пунктирная рамка, под файлом она подсвечивается.
struct ShelfView: View {
    let model: IslandModel
    @State private var targeted = false

    private var store: ShelfStore? { model.shelf }

    var body: some View {
        let tint = ModuleColor.notch.color
        VStack(spacing: 0) {
            if let store, !store.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Spacing.s) {
                        ForEach(store.items) { item in
                            ShelfTile(item: item, store: store)
                                .transition(.asymmetric(
                                    insertion: .modifier(active: DropInModifier(progress: 0),
                                                         identity: DropInModifier(progress: 1))
                                        .animation(Springs.gesture),
                                    removal: .scale(scale: 0.6).combined(with: .opacity)))
                        }
                        if model.dropArmed { AddTile(targeted: targeted, tint: tint).transition(.reveal) }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
                .frame(height: 84)
                Spacer(minLength: 0)
                HStack {
                    Text(Self.summary(store.items.count))
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    Button("Очистить") { withAnimation(Springs.island) { store.clear() } }
                        .buttonStyle(.plain)
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                .frame(height: 18)
            } else {
                EmptyDropZone(targeted: targeted, tint: tint)
            }
        }
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, model.notch.height + 10)
        .padding(.bottom, Spacing.m)
        .overlay {
            // Рамка всей полки, пока над островом тянут файл.
            if model.dropArmed, let store, !store.isEmpty {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(tint.opacity(targeted ? 0.9 : 0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .padding(.horizontal, 8)
                    .padding(.top, model.notch.height + 4)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: ShelfDrop.types, isTargeted: $targeted) { providers in
            guard let store else { return false }
            let ok = ShelfDrop.accept(providers, into: store)
            ShelfDrop.log.info("Бросили на полку: \(providers.count) шт., принято: \(ok)")
            if ok { Haptics.tap() }
            return ok
        }
        .onChange(of: targeted) { _, on in
            ShelfDrop.log.info("Файл над полкой: \(on)")
            if on { Haptics.tap() }
        }
        .animation(Springs.island, value: store?.items.count)
        .animation(Springs.control, value: targeted)
        .onAppear { store?.refresh() }
    }

    static func summary(_ n: Int) -> String {
        String(localized: "\(n) файлов", comment: "plural")
    }
}

/// Файл «падает» на полку: сверху, из размытия, с перелётом.
struct DropInModifier: ViewModifier {
    let progress: Double
    func body(content: Content) -> some View {
        content
            .offset(y: (1 - progress) * -28)
            .scaleEffect(0.6 + 0.4 * progress)
            .blur(radius: (1 - progress) * 6)
            .opacity(progress)
    }
}

/// Плитка файла: превью или значок, имя. Тянется наружу, двойной клик открывает,
/// крестик при наведении убирает с полки. Пропавший оригинал — блёклая плитка «удалён».
struct ShelfTile: View {
    let item: ShelfItem
    let store: ShelfStore
    @State private var hovering = false

    var body: some View {
        let missing = store.missing.contains(item.id)
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let img = store.thumbnails[item.id] {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "doc").font(.system(size: 26)).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(width: 64, height: 60)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.1 : 0.05)))
                if hovering {
                    Button { withAnimation(Springs.island) { store.remove(item.id) } } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.textPrimary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color(white: 0.25)))
                    }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: 5, y: -5)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            Text(missing ? String(localized: "удалён") : item.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(missing ? Palette.danger : Palette.textSecondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: 72)
        }
        .opacity(missing ? 0.45 : 1)
        .scaleEffect(hovering ? 1.04 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
        .onTapGesture(count: 2) { if !missing { NSWorkspace.shared.open(item.url) } }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
        }
        .contextMenu {
            Button("Открыть") { NSWorkspace.shared.open(item.url) }.disabled(missing)
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }.disabled(missing)
            Divider()
            Button("Убрать с полки") { withAnimation(Springs.island) { store.remove(item.id) } }
        }
        .help(item.path)
    }
}

/// Слот «ещё» в конце ряда, пока тянут файл.
struct AddTile: View {
    let targeted: Bool
    let tint: Color

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "plus").font(.system(size: 20, weight: .semibold))
                .foregroundStyle(targeted ? tint : Palette.textSecondary)
                .frame(width: 64, height: 60)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(targeted ? tint : Palette.textSecondary.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            Text("ещё").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
        .scaleEffect(targeted ? 1.06 : 1)
    }
}

/// Пустая полка: пунктирная зона «Перетащи сюда файлы».
struct EmptyDropZone: View {
    let targeted: Bool
    let tint: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(targeted ? tint : Palette.textSecondary)
                .contentTransition(.symbolEffect(.replace))
            Text(targeted ? String(localized: "Отпускай") : String(localized: "Перетащи сюда файлы"))
                .font(Typo.body).foregroundStyle(Palette.textPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(targeted ? tint.opacity(0.12) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(targeted ? tint : Palette.textSecondary.opacity(0.45),
                          style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        .scaleEffect(targeted ? 1.02 : 1)
    }
}

/// Вкладки развёрнутого острова — в полосе по бокам от выреза камеры: «Плеер» и «Календарь» слева,
/// «Полка» и «Таймер» справа. Подпись у выбранной вкладки выезжает, у остальных — значок (и число или время).
struct IslandTabs: View {
    let model: IslandModel
    /// Невидимая копия для замера ширины: без отметок для Кляксы.
    var measuring = false

    var body: some View {
        let count = model.shelf?.items.count ?? 0
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                homeTab.modifier(TourMark(model: model, key: "home", off: measuring))
                tab(.player, symbol: "music.note", title: String(localized: "Плеер"), badge: nil)
                tab(.calendar, symbol: "calendar", title: String(localized: "Календарь"), badge: nil)
                ForEach(IslandExtras.shared.tabs) { t in
                    tab(.extra(t.id), symbol: t.symbol, title: t.title, badge: nil)
                }
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: model.notch.width)
            HStack(spacing: 2) {
                tab(.shelf, symbol: "tray", title: String(localized: "Полка"), badge: count > 0 ? "\(count)" : nil)
                // Часы нужны, только пока таймер идёт: без него вкладка не меняется.
                if model.timer?.isActive == true {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        tab(.timer, symbol: "timer", title: String(localized: "Таймер"), badge: timerBadge(ctx.date))
                    }
                } else {
                    tab(.timer, symbol: "timer", title: String(localized: "Таймер"), badge: nil)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: model.notch.height)
        .animation(Springs.control, value: model.content)
    }

    /// «Главная» — только значок (подписи остальных вкладок и так едва помещаются у выреза).
    private var homeTab: some View {
        let selected: Bool = {
            if case .widget = model.content { return true }
            return model.content == .home
        }()
        return Button { model.switchTab(.home) } label: {
            Image(systemName: "square.grid.2x2.fill").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 26, height: 22)
                .background(Capsule().fill(Color.white.opacity(selected ? 0.13 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .help("Главная")
    }

    private func timerBadge(_ now: Date) -> String? {
        guard let t = model.timer, t.isActive else { return nil }
        return t.state == .finished ? "0:00" : IslandTimer.format(t.remaining(at: now))
    }

    private func tab(_ which: IslandContent, symbol: String, title: String, badge: String?) -> some View {
        let selected = model.content == which
        return tabButton(which, symbol: symbol, title: title, badge: badge, selected: selected)
            .modifier(TourMark(model: model, key: String(describing: which), off: measuring))
    }

    private func tabButton(_ which: IslandContent, symbol: String, title: String, badge: String?, selected: Bool) -> some View {
        Button { model.switchTab(which) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if selected {
                    Text(title).font(.system(size: 12, weight: .semibold))
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
                if let badge {
                    Text(badge).font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
            .padding(.horizontal, selected ? 10 : 7)
            .frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(selected ? 0.13 : 0)))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(IslandPressStyle())
    }
}

/// Вкладка запоминает своё место (Клякса показывает на неё щупальцем) и подсвечивается во время обхода.
struct TourMark: ViewModifier {
    let model: IslandModel
    let key: String
    /// Копия для замера: места не запоминает (иначе перебивала бы настоящие вкладки).
    var off = false

    @ViewBuilder func body(content: Content) -> some View {
        if off {
            content
        } else {
            marked(content)
        }
    }

    private func marked(_ content: Content) -> some View {
        let on = model.tourTab == key
        return content
            .background(Capsule().fill(KColor.mint.color.opacity(on ? 0.16 : 0)))
            .overlay(Capsule().strokeBorder(KColor.mint.color.opacity(on ? 0.9 : 0), lineWidth: 1.2))
            .scaleEffect(on ? 1.08 : 1)
            .animation(Springs.control, value: on)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("island")) } action: { model.tabFrames[key] = $0 }
            .onDisappear { model.tabFrames[key] = nil }
    }
}

/// Счётчик полки в покое: значок слева от выреза, число справа.
struct ShelfBadgeView: View {
    let count: Int
    let notch: CGSize

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "tray.full.fill").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ModuleColor.notch.color)
                .frame(width: IslandModel.badgeSide)
            Spacer(minLength: notch.width)
            Text("\(count)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
                .frame(width: IslandModel.badgeSide)
        }
        .frame(height: notch.height)
    }
}
