import AppKit
import Core
import ImageIO
import SwiftUI
import os

/// Панель истории буфера (в системном виде — `ClipboardSystemView`): открывается по хоткею у курсора или по центру экрана, фокус сразу в поиске.
/// Клавиши: ↩ копировать, ⌥↩ вставить, ⌥⇧↩ вставить без форматирования (с «вставлять сразу» ↩ и ⌥↩
/// меняются местами), ⌘1–⌘9 — запись по номеру (с ⌥ — вставить, с ⌥⇧ — без форматирования), ⌘+буква — закреплённая,
/// ⌥P — закрепить, ⌥⌫ — удалить, ⌥⌘⌫ — очистить историю (⇧ — вместе с закреплёнными), Esc — очистить поиск, затем закрыть.
final class ClipboardPanelController {
    nonisolated deinit {}
    let model: ClipPanelModel
    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private let panel: FloatingPanelController
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?   // куда вставлять: приложение, где был курсор ввода
    private let log = Log.logger("clipboard")

    init(store: ClipboardStore, monitor: ClipboardMonitor) {
        self.store = store
        self.monitor = monitor
        let model = ClipPanelModel(store: store)
        self.model = model
        var choose: ((ClipItem, ClipPanelModel.Action) -> Void)?
        var clear: ((ClipPanelModel.ClearScope) -> Void)?
        var settings: (() -> Void)?
        panel = FloatingPanelController(styled: true) {
            ClipboardPanelView(model: model, choose: { item, action in choose?(item, action) },
                               pin: { item in withAnimation(Springs.gesture) { store.togglePin(item) }; model.clamp() },
                               delete: { item in store.delete(item); model.clamp() },
                               clear: { scope in clear?(scope) },
                               openSettings: { settings?() })
        }
        panel.closesOnEscape = false
        panel.onClose = { [weak self] in
            self?.removeKeys()
            // Крупные превью картинок в фоне не держим.
            Thumbnails.purgeLarge()
        }
        choose = { [weak self] item, action in self?.choose(item, action) }
        clear = { [weak self] scope in self?.clear(scope) }
        settings = { [weak self] in self?.openSettings() }
    }

    var isOpen: Bool { panel.isVisible }

    func toggle() { isOpen ? panel.close() : open() }

    func open() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        // Копию, сделанную только что, показываем сразу, не дожидаясь опроса.
        monitor.pollNow()
        model.prepare()
        let mouse = NSEvent.mouseLocation
        let vf = (NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main)?.visibleFrame ?? .zero
        let inset: CGFloat = 12
        switch ClipPrefs.position {
        case "topRight": panel.show(at: NSPoint(x: vf.maxX - inset, y: vf.maxY - inset), anchor: .topRight)
        case "topLeft": panel.show(at: NSPoint(x: vf.minX + inset, y: vf.maxY - inset), anchor: .topLeft)
        case "bottomRight": panel.show(at: NSPoint(x: vf.maxX - inset, y: vf.minY + inset), anchor: .bottomRight)
        case "bottomLeft": panel.show(at: NSPoint(x: vf.minX + inset, y: vf.minY + inset), anchor: .bottomLeft)
        case "center": panel.show(at: NSPoint(x: vf.midX, y: vf.midY + 40), anchor: .center)
        default: panel.show(at: NSPoint(x: mouse.x + 4, y: mouse.y - 4), anchor: .topLeft)
        }
        installKeys()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.log.info("Панель буфера открыта: ключевое окно = \(self.panel.isKey), активно приложение = \(NSApp.isActive)")
        }
    }

    func close() {
        panel.close()
        Thumbnails.purgeLarge()
    }

    private func clear(_ scope: ClipPanelModel.ClearScope) {
        store.clear(includingPinned: scope == .all)
        model.confirmClear = nil
        model.clamp()
        Toasts.shared.show(scope == .all ? String(localized: "История очищена") : String(localized: "Очищено, кроме закреплённого"),
                           symbol: "trash", tint: ModuleColor.clipboard.color)
    }

    private func openSettings() {
        panel.close()
        NotificationCenter.default.post(name: .mmpOpenSettings, object: "clipboard")
    }

    // MARK: Выбор

    func choose(_ item: ClipItem, _ action: ClipPanelModel.Action) {
        let paste = action == .paste || action == .pastePlain
        write(item, plain: action == .pastePlain || (action == .copy && ClipPrefs.plainByDefault))
        store.touch(item)
        panel.close()
        log.info("Выбрано из истории: \(item.kind.rawValue, privacy: .public), \(paste ? "вставка" : "копия", privacy: .public)")
        if paste {
            // ⌘V должен уйти в приложение, где был курсор ввода. Если вперёд вышли мы — возвращаем его.
            var delay = 0.08
            if NSApp.isActive, let prev = previousApp {
                prev.activate()
                delay = 0.2
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { InputHub.postKey(PasteKey.code, flags: .maskCommand) }
        }
    }

    private func write(_ item: ClipItem, plain: Bool) {
        let pb = NSPasteboard.general
        let contents = store.contents(of: item)
        pb.clearContents()
        let string = contents.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }
            .flatMap { String(data: $0.data, encoding: .utf8) }
        if plain, let string {
            pb.setString(string, forType: .string)
        } else if item.kind == .file {
            let urls = contents.compactMap { String(data: $0.data, encoding: .utf8).flatMap(URL.init(string:)) }
            pb.writeObjects(urls as [NSURL])
        } else {
            let pbItem = NSPasteboardItem()
            for c in contents { pbItem.setData(c.data, forType: NSPasteboard.PasteboardType(c.type)) }
            pb.writeObjects([pbItem])
        }
        monitor.markOwnWrite()
    }

    // MARK: Клавиши

    private func installKeys() {
        removeKeys()
        let number = panel.windowNumber
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.windowNumber == number else { return e }
            let handled = MainActor.assumeIsolated { self?.key(e) ?? false }
            return handled ? nil : e
        }
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private static let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// Латинская буква по коду клавиши (ANSI).
    private static let letters: [UInt16: String] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
    ]

    private func key(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection([.command, .option, .shift, .control])
        // В русской раскладке здесь «с» вместо «c» — тогда буква по коду клавиши.
        var chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if !chars.allSatisfy(\.isASCII), let latin = Self.letters[e.keyCode] { chars = latin }

        if let pending = model.confirmClear {
            if e.keyCode == 36 || e.keyCode == 76 {
                clear(pending)
            } else if e.keyCode == 53 { model.confirmClear = nil }
            return true
        }

        switch e.keyCode {
        case 53:                                            // Esc
            if model.query.isEmpty { panel.close() } else { model.query = "" }
            return true
        case 125: model.move(1); return true                // ↓
        case 126: model.move(-1); return true               // ↑
        case 121: model.move(8); return true                // Page Down
        case 116: model.move(-8); return true               // Page Up
        case 36, 76:                                         // ↩
            guard let item = model.selectedItem else { return true }
            choose(item, model.action(for: m))
            return true
        case 51 where m == [.option]:                       // ⌥⌫ — наведённый чип или выбранная строка
            if let item = model.selectedItem { store.delete(item); model.clamp() }
            return true
        case 51 where m == [.option, .command]: model.confirmClear = .unpinned; return true
        case 51 where m == [.option, .command, .shift]: model.confirmClear = .all; return true
        default: break
        }
        if m == [.command], e.keyCode == 43 { openSettings(); return true }   // ⌘,
        if m == [.control], ["n", "j"].contains(chars) { model.move(1); return true }
        if m == [.control], ["p", "k"].contains(chars) { model.move(-1); return true }
        if m == [.option], e.keyCode == 35 {                // ⌥P — наведённый чип или выбранная строка
            if let item = model.selectedItem {
                withAnimation(Springs.gesture) { store.togglePin(item) }
                // Выбор едет вместе с записью: она перескочила в закреплённые или обратно.
                if let i = model.results.firstIndex(where: { $0.item.id == item.id }) { model.selection = i }
            }
            return true
        }
        if m.contains(.command), let n = Self.digits[e.keyCode], let item = model.numbered(n) {
            choose(item, model.action(for: m.subtracting(.command)))
            return true
        }
        if m.contains(.command), chars.count == 1, let item = store.items.first(where: { $0.pin == chars }) {
            choose(item, model.action(for: m.subtracting(.command)))
            return true
        }
        return false
    }
}

// MARK: - Модель панели

@Observable final class ClipPanelModel {
    nonisolated deinit {}
    enum Action { case copy, paste, pastePlain }
    enum ClearScope { case unpinned, all }

    let store: ClipboardStore
    var query = "" { didSet { selection = 0; schedulePreview() } }
    var selection = 0 { didSet { schedulePreview() } }
    var preview: ClipItem?
    var confirmClear: ClearScope?
    var opened = Date()
    @ObservationIgnored private var previewWork: DispatchWorkItem?

    init(store: ClipboardStore) { self.store = store }

    /// Закреплённые — обычными строками своей группой (сверху или снизу), дальше остальные; группы делит разделитель.
    var results: [ClipSearch.Result] {
        let all = ClipSearch.run(query, in: store.items, mode: ClipPrefs.searchMode)
        let pinned = all.filter { $0.item.pin != nil }, rest = all.filter { $0.item.pin == nil }
        return ClipPrefs.pinsAtTop ? pinned + rest : rest + pinned
    }
    var selectedItem: ClipItem? { results.indices.contains(selection) ? results[selection].item : nil }

    /// ⌘1–⌘9 — по порядку среди незакреплённых, как подписано в строках.
    func numbered(_ n: Int) -> ClipItem? {
        let rest = results.filter { $0.item.pin == nil }
        return rest.indices.contains(n - 1) ? rest[n - 1].item : nil
    }

    func prepare() {
        query = ""
        selection = 0
        preview = nil
        confirmClear = nil
        opened = Date()
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = min(max(selection + delta, 0), results.count - 1)
    }

    func clamp() { selection = min(selection, max(results.count - 1, 0)) }

    /// Что делает ↩ с модификаторами — с учётом «вставлять сразу» и «без форматирования по умолчанию».
    func action(for m: NSEvent.ModifierFlags) -> Action {
        let pasteDefault = ClipPrefs.pasteByDefault
        if m == [.option, .shift] { return .pastePlain }
        if m == [.option] { return pasteDefault ? .copy : .paste }
        if pasteDefault { return ClipPrefs.plainByDefault ? .pastePlain : .paste }
        return .copy
    }

    private func schedulePreview() {
        preview = nil
        previewWork?.cancel()
        let delay = ClipPrefs.previewDelay
        guard delay > 0 else { return }
        let work = DispatchWorkItem { [weak self] in self?.preview = self?.selectedItem }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: - Вид

struct ClipboardPanelView: View {
    let model: ClipPanelModel
    let choose: (ClipItem, ClipPanelModel.Action) -> Void
    let pin: (ClipItem) -> Void
    let delete: (ClipItem) -> Void
    let clear: (ClipPanelModel.ClearScope) -> Void
    let openSettings: () -> Void
    @FocusState private var searchFocused: Bool
    @Environment(\.themeStyle) private var style

    private static let width: CGFloat = 420
    private static let height: CGFloat = 520

    var body: some View {
        Group {
            if style == .native {
                ClipboardSystemView(model: model, searchFocused: $searchFocused, choose: choose, pin: pin,
                                    delete: delete, clear: clear, openSettings: openSettings)
            } else {
                island
            }
        }
        .frame(width: Self.width, height: Self.height)
        .onAppear { searchFocused = true }
        // При каждом открытии возвращаем фокус в поиск: после закрытия окно теряет первого ответчика.
        .onChange(of: model.opened) { _, _ in
            searchFocused = false
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private var island: some View {
        VStack(spacing: 0) {
            search
            Rectangle().fill(Palette.panelBorder).frame(height: 1)
            ZStack(alignment: .bottom) {
                list
                if let item = model.preview { PreviewCard(item: item, store: model.store)
                    // Уходит быстрее, чем появляется: просто гаснет.
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)) }
                if let scope = model.confirmClear { confirm(scope) }
            }
            .animation(Springs.panel, value: model.preview?.id)
            Rectangle().fill(Palette.panelBorder).frame(height: 1)
            footer
        }
    }

    private var search: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
            TextField("Поиск в истории", text: Bindable(model).query)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.textPrimary)
                .focused($searchFocused)
            if ClipPrefs.paused {
                Label("Пауза", systemImage: "pause.circle.fill").font(Typo.caption).foregroundStyle(Palette.warning)
            }
            Text("\(model.store.items.count)").font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, Spacing.l)
        .frame(height: 48)
    }

    private var list: some View {
        let results = model.results
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if results.isEmpty { empty }
                    let rest = results.filter { $0.item.pin == nil }.map(\.item.id)
                    ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                        // Разделитель между закреплёнными и остальными.
                        if i > 0, (results[i - 1].item.pin == nil) != (r.item.pin == nil) {
                            Rectangle().fill(Palette.panelBorder).frame(height: 1)
                                .padding(.horizontal, Spacing.s).padding(.vertical, Spacing.xs)
                        }
                        let number = rest.firstIndex(of: r.item.id).map { $0 + 1 }
                        ClipRow(result: r, number: number, selected: i == model.selection, store: model.store)
                            .id(r.id)
                            .onTapGesture {
                                model.selection = i
                                choose(r.item, model.action(for: NSEvent.modifierFlags.intersection([.option, .shift])))
                            }
                            .onHover { if $0 { model.selection = i } }
                            .contextMenu { ClipMenu(item: r.item, choose: choose, pin: pin, delete: delete) }
                    }
                }
                .padding(Spacing.s)
            }
            .onChange(of: model.selection) { _, s in
                if results.indices.contains(s) { proxy.scrollTo(results[s].id) }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: Spacing.s) {
            Image(systemName: model.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass").font(.system(size: 26)).foregroundStyle(Palette.textSecondary)
            Text(model.query.isEmpty ? String(localized: "История пуста") : String(localized: "Ничего не найдено"))
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.top, 120)
    }

    private func confirm(_ scope: ClipPanelModel.ClearScope) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "trash").foregroundStyle(Palette.danger)
            Text(scope == .all ? String(localized: "Очистить всю историю и закреплённое?") : String(localized: "Очистить историю, кроме закреплённого?"))
                .font(Typo.caption).foregroundStyle(Palette.textPrimary)
            Spacer()
            KeyHint(String(localized: "↩ да")); KeyHint(String(localized: "Esc нет"))
        }
        .padding(Spacing.m)
        .background(Palette.panelSolid, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.danger.opacity(0.5)))
        .padding(Spacing.s)
    }

    /// Подсказки внизу: четыре, если влезают, иначе три (без «без формата», он есть в контекстном меню).
    private var footer: some View {
        let pasteDefault = ClipPrefs.pasteByDefault
        let enter = hint("↩", pasteDefault ? String(localized: "Вставка") : String(localized: "Копия"))
        let option = hint("⌥↩", pasteDefault ? String(localized: "Копия") : String(localized: "Вставка"))
        let pin = hint("⌥P", String(localized: "Закрепить"))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.l) { enter; option; hint("⌥⇧↩", String(localized: "Без формата")); pin; Spacer(minLength: 0) }
            HStack(spacing: Spacing.l) { enter; option; pin; Spacer(minLength: 0) }
        }
        .padding(.horizontal, Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 36)
        .clipped()
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            KeyHint(key).fixedSize()
            Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
        }
    }
}

/// Контекстное меню записи — общее для обоих видов панели.
struct ClipMenu: View {
    let item: ClipItem
    let choose: (ClipItem, ClipPanelModel.Action) -> Void
    let pin: (ClipItem) -> Void
    let delete: (ClipItem) -> Void

    var body: some View {
        Button("Копировать") { choose(item, .copy) }
        Button("Вставить") { choose(item, .paste) }
        Button("Вставить без форматирования") { choose(item, .pastePlain) }
        Divider()
        Button(item.pin == nil ? String(localized: "Закрепить") : String(localized: "Открепить")) { pin(item) }
        Button("Удалить", role: .destructive) { delete(item) }
    }
}

/// Строка истории: значок типа, одна строка с подсветкой совпадений, источник и время, клавиша ⌘1–⌘9.
/// Без анимации появления: панель открывают десятки раз в день.
struct ClipRow: View {
    let result: ClipSearch.Result
    let number: Int?          // ⌘1–⌘9 для незакреплённых
    let selected: Bool
    let store: ClipboardStore

    private var item: ClipItem { result.item }

    var body: some View {
        HStack(spacing: Spacing.s + 2) {
            ClipThumb(item: item, store: store)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlighted)
                    .font(Typo.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Text(meta).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            if let pin = item.pin {
                KeyHint("⌘\(pin.uppercased())")
            } else if let number, number <= 9 {
                KeyHint("⌘\(number)")
            }
        }
        .padding(.horizontal, Spacing.s + 2)
        .frame(height: 46)
        // Выбор: нейтральная заливка, текст остаётся основным.
        .background(selected ? Palette.fillStrong : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .contentShape(Rectangle())
    }

    private var highlighted: AttributedString {
        let line = item.title.replacingOccurrences(of: "\n", with: " ⏎ ")
        guard !result.ranges.isEmpty, line == item.title else { return AttributedString(line) }
        var a = AttributedString(item.title)
        for r in result.ranges {
            if let lower = AttributedString.Index(r.lowerBound, within: a), let upper = AttributedString.Index(r.upperBound, within: a) {
                a[lower..<upper].font = .system(size: 13, weight: .bold)
                a[lower..<upper].foregroundColor = Palette.accent
            }
        }
        return a
    }

    private var meta: String {
        var parts: [String] = []
        if let app = item.app, let name = AppNames.name(for: app) { parts.append(name) }
        parts.append(RelativeTime.string(item.lastCopiedAt))
        // Счётчик копий только в превью: в каждой строке он шум.
        return parts.joined(separator: " · ")
    }
}

/// Значок записи: миниатюра картинки, образец цвета, значок файла или приложения-источника.
struct ClipThumb: View {
    let item: ClipItem
    let store: ClipboardStore
    var size: CGFloat = 28

    var body: some View {
        Group {
            switch item.kind {
            case .image:
                ClipImage(item: item, store: store, tier: .row) { img in
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } placeholder: { _ in symbol("photo") }
            case .color:
                RoundedRectangle(cornerRadius: size * 0.21).fill(Color(hexString: item.title) ?? .gray)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.21).strokeBorder(Palette.panelBorder))
                    .padding(size / 7)
            case .file:
                if let img = Thumbnails.fileIcon(for: item, store: store) { Image(nsImage: img).resizable() } else { symbol("doc") }
            case .link: symbol("link")
            case .rich: appOr("textformat")
            case .text: appOr("text.alignleft")
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 4, style: .continuous))
    }

    @ViewBuilder private func appOr(_ s: String) -> some View {
        if ClipPrefs.showAppIcons, let app = item.app, let icon = AppNames.icon(for: app) {
            Image(nsImage: icon).resizable()
        } else { symbol(s) }
    }

    /// Значок типа без плитки: сам по себе он не содержимое.
    private func symbol(_ s: String) -> some View {
        Image(systemName: s).font(.system(size: size > 20 ? 15 : 11, weight: .regular)).foregroundStyle(.secondary)
            .frame(width: size, height: size)
    }
}

/// Превью: полный текст или картинка, источник, сколько раз и когда копировали.
struct PreviewCard: View {
    let item: ClipItem
    let store: ClipboardStore
    /// Для какой записи миниатюру получить не удалось — тогда показываем текст.
    @State private var failedKey: String?
    @Environment(\.themeStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if item.kind == .image, failedKey != Thumbnails.key(item, .preview) {
                ClipImage(item: item, store: store, tier: .preview) { img in
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 150)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.tile))
                } placeholder: { failed in
                    // Пока миниатюра готовится — пустое место того же размера; не вышло — текст, как раньше.
                    Color.clear
                        .aspectRatio(item.imageSize.map { $0.width / max($0.height, 1) } ?? 16 / 10, contentMode: .fit)
                        .frame(maxHeight: 150)
                        .onChange(of: failed, initial: true) { _, f in if f { failedKey = Thumbnails.key(item, .preview) } }
                }
            } else if fullText.count > 400 || fullText.filter({ $0 == "\n" }).count > 8 {
                ScrollView {
                    Text(fullText).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(height: 150)
            } else {
                // Короткий текст — карточка по размеру текста, без пустого места.
                Text(fullText).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Text(details).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .padding(Spacing.m)
        .background(style == .native ? Color(nsColor: .windowBackgroundColor) : Palette.panelSolid, in: shape)
        .overlay(shape.strokeBorder(Palette.panelBorder))
        .shadow(color: .black.opacity(style == .native ? 0.2 : 0.4), radius: 12, y: -4)
        .padding(Spacing.s)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: style == .native ? 8 : Radius.card, style: .continuous)
    }

    private var fullText: String {
        let c = store.contents(of: item)
        if item.kind == .file {
            return c.compactMap { String(data: $0.data, encoding: .utf8).flatMap(URL.init(string:))?.path }.joined(separator: "\n")
        }
        let s = c.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }.flatMap { String(data: $0.data, encoding: .utf8) } ?? item.title
        return String(s.prefix(4000))
    }

    private var details: String {
        var p: [String] = []
        if let app = item.app, let name = AppNames.name(for: app) { p.append(String(localized: "Из «\(name)»")) }
        if let size = item.imageSize { p.append("\(Int(size.width))×\(Int(size.height))") }
        p.append(String(localized: "скопировано \(item.copies) раз", comment: "plural"))
        let first = item.firstCopiedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLocale.current))
        p.append(String(localized: "впервые \(first)"))
        return p.joined(separator: " · ")
    }
}

// MARK: - Вспомогательное

enum AppNames {
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]

    static func name(for id: String) -> String? {
        if let n = names[id] { return n }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let n = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        names[id] = n
        return n
    }

    static func icon(for id: String) -> NSImage? {
        if let i = icons[id] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        icons[id] = i
        return i
    }
}

/// Миниатюра картинки из истории: из кеша сразу, иначе читается и декодируется в фоне.
struct ClipImage<Content: View, Placeholder: View>: View {
    let item: ClipItem
    let store: ClipboardStore
    let tier: Thumbnails.Tier
    @ViewBuilder let content: (NSImage) -> Content
    /// Аргумент — миниатюру получить не удалось.
    @ViewBuilder let placeholder: (Bool) -> Placeholder
    @State private var loaded: (key: String, image: NSImage?)?

    var body: some View {
        let key = Thumbnails.key(item, tier)
        Group {
            // Пока крупное превью готовится — растягиваем миниатюру строки из кеша, без мигания.
            if let img = Thumbnails.cached(key) ?? (loaded?.key == key ? loaded?.image : nil)
                ?? (tier == .preview ? Thumbnails.cached(Thumbnails.key(item, .row)) : nil) {
                content(img)
            } else {
                placeholder(loaded?.key == key && loaded?.image == nil)
            }
        }
        .task(id: key) {
            // Уже в кеше (другая строка успела) — load вернёт сразу, а состояние перерисует вид.
            let img = await Thumbnails.load(item, store: store, tier: tier)
            guard !Task.isCancelled else { return }
            loaded = (key, img)
        }
    }
}

enum Thumbnails {
    /// Строка списка (28 пт) или превью (до 150 пт по высоте и ширине панели).
    enum Tier { case row, preview }
    /// Превью — не больше этого по длинной стороне.
    private static let maxPixel = 720
    /// Строке хватает короткой стороны в 64 px (28 пт на Retina с запасом).
    private static let rowShortSide = 64.0
    /// Маленькие миниатюры строк дёшевы — держим много; крупные превью — несколько, и чистим при закрытии панели.
    private static let rows: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        c.totalCostLimit = 12_000_000
        return c
    }()
    private static let previews: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 8
        c.totalCostLimit = 24_000_000
        return c
    }()

    /// Ключ по содержимому: номер записи после удаления может достаться другой картинке.
    static func key(_ item: ClipItem, _ tier: Tier) -> String { "\(item.id)-\(item.hash)-\(tier == .row ? "r" : "p")" }

    static func cached(_ key: String) -> NSImage? {
        let k = key as NSString
        return key.hasSuffix("-r") ? rows.object(forKey: k) : previews.object(forKey: k)
    }

    static func purgeLarge() { previews.removeAllObjects() }

    /// Декодированная картинка между потоками: CGImage неизменяем.
    nonisolated private struct Decoded: @unchecked Sendable { let image: CGImage }

    static func load(_ item: ClipItem, store: ClipboardStore, tier: Tier) async -> NSImage? {
        let k = Self.key(item, tier)
        if let i = cached(k) { return i }
        guard let data = await store.imageData(of: item) else { return nil }
        var px = maxPixel
        if tier == .row, let size = item.imageSize, size.width > 0, size.height > 0 {
            // Строка обрезает картинку до квадрата: короткая сторона должна остаться не меньше 64 px.
            let long = max(size.width, size.height), short = min(size.width, size.height)
            px = min(maxPixel, Int((rowShortSide * long / short).rounded(.up)))
        }
        let limit = px
        let decoded = await Task.detached(priority: .userInitiated) { () -> Decoded? in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true,
                      kCGImageSourceThumbnailMaxPixelSize: limit,
                  ] as CFDictionary) else { return nil }
            return Decoded(image: cg)
        }.value
        guard let cg = decoded?.image else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let cost = cg.width * cg.height * 4
        if tier == .row { rows.setObject(img, forKey: k as NSString, cost: cost) }
        else { previews.setObject(img, forKey: k as NSString, cost: cost) }
        return img
    }

    static func fileIcon(for item: ClipItem, store: ClipboardStore) -> NSImage? {
        guard let s = store.contents(of: item).first.flatMap({ String(data: $0.data, encoding: .utf8) }),
              let url = URL(string: s) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

enum RelativeTime {
    private static let f: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = AppLocale.current
        f.unitsStyle = .short
        return f
    }()

    static func string(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 30 ? String(localized: "только что") : f.localizedString(for: date, relativeTo: Date())
    }
}

extension Color {
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else { return nil }
        self.init(hex: v)
    }
}
