import AppKit
import Core
import SwiftUI

/// «Рабочий стол»: слева компактный фокус (музыка, таймер или день) и три тумблера,
/// справа — живая Полка с файлами и быстрая Заметка в один клик.
struct DeskHome: View {
    let model: IslandModel

    static let width: CGFloat = 548
    static let band: CGFloat = 136
    static let pad: CGFloat = 14
    static let gap: CGFloat = 10
    static let modeKey = "module.notch.desk.mode"

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 260), 590), height: m.notch.height + band)
    }

    private enum RightMode: String { case shelf, note }

    @AppStorage(DeskHome.modeKey) private var modeRaw = RightMode.shelf.rawValue
    @AppStorage("module.notch.note") private var noteText = ""
    @FocusState private var noteFocused: Bool
    @State private var appeared = false
    @State private var dropTargeted = false

    private var mode: RightMode { RightMode(rawValue: modeRaw) ?? .shelf }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        let _ = model.tick
        let s = Self.size(model)
        let focus = SimpleHomeFocus.resolve(model)
        let colW = (s.width - 2 * Self.pad - Self.gap) / 2
        let bodyH = Self.band - 22

        HStack(alignment: .top, spacing: Self.gap) {
            VStack(spacing: Self.gap) {
                leftFocusTile(focus)
                    .frame(height: bodyH - 32 - Self.gap)
                HStack(spacing: 6) {
                    SimpleTimerToggle(model: model, layout: .pill)
                    SimpleAwakeToggle(model: model, layout: .pill)
                    SimpleMicToggle(model: model, layout: .pill)
                }
                .frame(height: 32)
            }
            .frame(width: colW, height: bodyH)
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.95)
            .animation(HomeAnim.spring(0.45, 0.78, delay: 0.03), value: appeared)

            rightPanel
                .frame(width: colW, height: bodyH)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.95)
                .animation(HomeAnim.spring(0.45, 0.78, delay: 0.07), value: appeared)
        }
        .padding(.horizontal, Self.pad)
        .padding(.top, model.notch.height + 8)
        .padding(.bottom, Self.pad)
        .frame(width: s.width, height: s.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            model.hub?.weather.refreshIfStale()
            model.shelf?.refresh()
            appeared = false
            withAnimation { appeared = true }
        }
        .onDisappear {
            if model.noteEditing { model.noteEditing = false }
        }
    }

    // MARK: Левая колонка

    @ViewBuilder private func leftFocusTile(_ focus: SimpleHomeFocus) -> some View {
        switch focus {
        case .music(let player, let info):
            let accent = SimpleHomeData.accent(for: info)
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    ArtworkView(info: info, size: 42, radius: 11)
                        .frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 1) {
                        MarqueeText(text: info.cleanTitle, font: .system(size: 13, weight: .semibold), running: info.playing)
                            .foregroundStyle(Palette.textPrimary)
                            .frame(height: 17)
                        Text(info.artist.isEmpty ? info.appName : info.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        SimpleTransportButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 28, iconSize: 12, solid: true) {
                            player.send(.toggle)
                        }
                        SimpleTransportButton(symbol: "forward.fill", size: 26, iconSize: 11) {
                            player.send(.next)
                        }
                    }
                }
                SimpleScrubber(info: info, tint: accent) { player.seek(to: $0) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simpleTile(radius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture { model.switchTab(.player) }

        case .timer(let t):
            SimpleTimerCountdown(timer: t) { remaining, running in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : String(localized: "Таймер"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(t.tint)
                        Text(t.state == .finished ? String(localized: "Время вышло") : IslandTimer.format(remaining))
                            .font(.system(size: t.state == .finished ? 18 : 26, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary)
                            .contentTransition(.numericText(countsDown: true))
                    }
                    Spacer(minLength: 4)
                    Button {
                        if t.state == .finished { t.stop() } else { t.toggle() }
                        Haptics.tap()
                    } label: {
                        Text(t.state == .finished ? String(localized: "Готово") : (running ? String(localized: "Пауза") : String(localized: "Старт")))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x231600))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Capsule().fill(Palette.accent))
                    }
                    .buttonStyle(IslandPressStyle())
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .simpleTile(radius: 16)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { model.switchTab(.timer) }
            }

        case .calm:
            let now = Date()
            let event = SimpleHomeData.nextEvent(model, now: now)
            let weather = model.hub?.weather.data
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SimpleHomeData.dateLabel(now: now))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    if let e = event {
                        HStack(spacing: 5) {
                            Circle().fill(Color(nsColor: e.color)).frame(width: 6, height: 6)
                            Text("\(SimpleHomeData.eventTime(e, now: now)) \(e.title)")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("Сегодня встреч нет")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let d = weather {
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 4) {
                            Image(systemName: Sky(code: d.code).symbol(day: d.isDay(at: now)))
                                .symbolRenderingMode(.multicolor)
                                .font(.system(size: 15))
                            Text(WeatherUnits.deg(d.temp))
                                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Palette.textPrimary)
                        }
                        Text(Sky(code: d.code).title)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simpleTile(radius: 16, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture { model.switchTab(.calendar) }
        }
    }

    // MARK: Правая карточка: Полка / Заметка

    private var rightPanel: some View {
        let count = model.shelfCount
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    segmentButton(
                        title: count > 0 ? String(localized: "Полка · \(count)") : String(localized: "Полка"),
                        active: mode == .shelf
                    ) {
                        if model.noteEditing { model.noteEditing = false }
                        withAnimation(Springs.control) { modeRaw = RightMode.shelf.rawValue }
                    }
                    segmentButton(title: String(localized: "Заметка"), active: mode == .note) {
                        withAnimation(Springs.control) { modeRaw = RightMode.note.rawValue }
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.white.opacity(0.07)))

                Spacer(minLength: 0)

                if mode == .shelf, count > 0 {
                    Button {
                        model.switchTab(.shelf)
                        Haptics.tap()
                    } label: {
                        Text("Все")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                } else if mode == .note, model.noteEditing {
                    Button {
                        model.noteEditing = false
                        Haptics.tap()
                    } label: {
                        Text("Готово")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if mode == .shelf {
                shelfBody
            } else {
                noteBody
            }
        }
        .padding(10)
        .simpleTile(radius: 16, tint: dropTargeted ? ModuleColor.notch.color : nil)
        .onDrop(of: ShelfDrop.types, isTargeted: $dropTargeted) { providers in
            guard let store = model.shelf else { return false }
            let ok = ShelfDrop.accept(providers, into: store)
            if ok {
                modeRaw = RightMode.shelf.rawValue
                Haptics.tap()
            }
            return ok
        }
        .animation(Springs.control, value: dropTargeted)
    }

    private func segmentButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.tap()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? Color.black : Palette.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 20)
                .background(Capsule().fill(active ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var shelfBody: some View {
        let store = model.shelf
        let items = Array((store?.items ?? []).suffix(2).reversed())
        if let store, !items.isEmpty {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    DeskShelfItem(item: item, store: store)
                }
                if items.count == 1 {
                    Button {
                        model.switchTab(.shelf)
                        Haptics.tap()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Кидай сюда")
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Button {
                model.switchTab(.shelf)
                Haptics.tap()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(dropTargeted ? ModuleColor.notch.color : Palette.textSecondary)
                        .contentTransition(.symbolEffect(.replace))
                    Text(dropTargeted ? String(localized: "Отпускай") : String(localized: "Перетащи сюда файлы"))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            dropTargeted ? ModuleColor.notch.color : Color.white.opacity(0.18),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var noteBody: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(Color.white.opacity(0.04))
            shape.strokeBorder(Color.white.opacity(model.noteEditing ? 0.22 : 0.06), lineWidth: 1)
            if model.noteEditing {
                TextEditor(text: $noteText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($noteFocused)
                    .padding(6)
                    .onAppear { DispatchQueue.main.async { noteFocused = true } }
                    .onExitCommand { model.noteEditing = false }
            } else {
                Text(noteText.isEmpty ? String(localized: "Щёлкни, чтобы написать") : noteText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(noteText.isEmpty ? Palette.textSecondary : Palette.textPrimary.opacity(0.92))
                    .lineSpacing(2)
                    .padding(9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { model.noteEditing = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Мини-плитка файла на «Рабочем столе»: тянется наружу, двойной щелчок открывает.
private struct DeskShelfItem: View {
    let item: ShelfItem
    let store: ShelfStore

    var body: some View {
        let missing = store.missing.contains(item.id)
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let img = store.thumbnails[item.id] {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                        .resizable()
                        .frame(width: 28, height: 28)
                }
            }
            Spacer(minLength: 0)
            Text(missing ? String(localized: "удалён") : item.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(missing ? Palette.danger : Palette.textPrimary.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .simpleTile(radius: 12, interactive: true)
        .opacity(missing ? 0.45 : 1)
        .onTapGesture(count: 2) { if !missing { NSWorkspace.shared.open(item.url) } }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Открыть") { NSWorkspace.shared.open(item.url) }.disabled(missing)
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }.disabled(missing)
            Divider()
            Button("Убрать с полки") { withAnimation(Springs.island) { store.remove(item.id) } }
        }
        .help(item.path)
    }
}
