import AppKit
import Core
import SwiftUI
import os

/// Панель истории буфера: открывается по хоткею у курсора или по центру экрана, фокус сразу в поиске.
/// Клавиши: ↩ копировать, ⌥↩ вставить, ⌥⇧↩ вставить без форматирования (с «вставлять сразу» ↩ и ⌥↩
/// меняются местами), ⌘1–⌘9 — запись по номеру (с ⌥ — вставить, с ⌥⇧ — без форматирования), ⌘+буква — закреплённая,
/// ⌥P — закрепить, ⌥⌫ — удалить, ⌥⌘⌫ — очистить историю (⇧ — вместе с закреплёнными), Esc — очистить поиск, затем закрыть.
final class ClipboardPanelController {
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
        panel = FloatingPanelController {
            ClipboardPanelView(model: model, choose: { item, action in choose?(item, action) },
                               pin: { item in withAnimation(Springs.gesture) { store.togglePin(item) }; model.clamp() },
                               delete: { item in store.delete(item); model.clamp() })
        }
        panel.closesOnEscape = false
        panel.onClose = { [weak self] in self?.removeKeys() }
        choose = { [weak self] item, action in self?.choose(item, action) }
    }

    var isOpen: Bool { panel.isVisible }

    func toggle() { isOpen ? panel.close() : open() }

    func open() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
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
            self.log.info("Панель буфера открыта: ключевое окно = \(NSApp.keyWindow?.windowNumber == self.panel.windowNumber), активно приложение = \(NSApp.isActive)")
        }
    }

    func close() { panel.close() }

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
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { InputHub.postKey(9, flags: .maskCommand) }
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

    private func key(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection([.command, .option, .shift, .control])
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""

        if let pending = model.confirmClear {
            if e.keyCode == 36 || e.keyCode == 76 {
                store.clear(includingPinned: pending == .all)
                model.confirmClear = nil
                Toasts.shared.show(pending == .all ? "История очищена полностью" : "История очищена, закреплённое осталось",
                                   symbol: "trash", tint: ModuleColor.clipboard.color)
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
            if let item = model.target { store.delete(item); model.hoveredPin = nil; model.clamp() }
            return true
        case 51 where m == [.option, .command]: model.confirmClear = .unpinned; return true
        case 51 where m == [.option, .command, .shift]: model.confirmClear = .all; return true
        default: break
        }
        if m == [.control], ["n", "j"].contains(chars) { model.move(1); return true }
        if m == [.control], ["p", "k"].contains(chars) { model.move(-1); return true }
        if m == [.option], e.keyCode == 35 {                // ⌥P — наведённый чип или выбранная строка
            if let item = model.target {
                withAnimation(Springs.gesture) { store.togglePin(item) }
                model.hoveredPin = nil
                model.clamp()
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
    enum Action { case copy, paste, pastePlain }
    enum ClearScope { case unpinned, all }

    let store: ClipboardStore
    var query = "" { didSet { selection = 0; schedulePreview() } }
    var selection = 0 { didSet { schedulePreview() } }
    var preview: ClipItem?
    var confirmClear: ClearScope?
    var opened = Date()
    /// Чип закреплённого под курсором: ⌥P и ⌥⌫ действуют на него.
    var hoveredPin: Int64?
    @ObservationIgnored private var previewWork: DispatchWorkItem?

    init(store: ClipboardStore) { self.store = store }

    /// Пустой запрос: закреплённые — чипами сверху, в списке только остальные. С запросом — все совпадения.
    var results: [ClipSearch.Result] {
        let all = ClipSearch.run(query, in: store.items, mode: ClipPrefs.searchMode)
        return query.isEmpty ? all.filter { $0.item.pin == nil } : all
    }
    var pinned: [ClipItem] { ClipSearch.order(store.items).filter { $0.pin != nil } }
    var selectedItem: ClipItem? { results.indices.contains(selection) ? results[selection].item : nil }
    var target: ClipItem? { hoveredPin.flatMap { id in store.items.first { $0.id == id } } ?? selectedItem }

    func numbered(_ n: Int) -> ClipItem? { results.indices.contains(n - 1) ? results[n - 1].item : nil }

    func prepare() {
        query = ""
        selection = 0
        preview = nil
        confirmClear = nil
        hoveredPin = nil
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
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 420
    private static let height: CGFloat = 520
    private var tint: Color { ModuleColor.clipboard.color }

    var body: some View {
        VStack(spacing: 0) {
            search
            if !model.pinned.isEmpty && model.query.isEmpty { pins }
            Rectangle().fill(Palette.panelBorder).frame(height: 1)
            ZStack(alignment: .bottom) {
                list
                if let item = model.preview { PreviewCard(item: item, store: model.store).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if let scope = model.confirmClear { confirm(scope) }
            }
            .animation(Springs.panel, value: model.preview?.id)
            Rectangle().fill(Palette.panelBorder).frame(height: 1)
            footer
        }
        .frame(width: Self.width, height: Self.height)
        .onAppear { searchFocused = true }
        // При каждом открытии возвращаем фокус в поиск: после закрытия окно теряет первого ответчика.
        .onChange(of: model.opened) { _, _ in
            searchFocused = false
            DispatchQueue.main.async { searchFocused = true }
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

    private var pins: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.s) {
                ForEach(model.pinned) { item in
                    Button { choose(item, model.action(for: NSEvent.modifierFlags.intersection([.option, .shift]))) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(tint)
                            Text(item.title).lineLimit(1).font(Typo.caption).foregroundStyle(Palette.textPrimary)
                                .frame(maxWidth: 140, alignment: .leading)
                            if let pin = item.pin { KeyHint("⌘\(pin.uppercased())") }
                        }
                        .padding(.leading, 10).padding(.trailing, 4).frame(height: 26)
                        .background(Palette.fill, in: Capsule())
                        .overlay(Capsule().strokeBorder(tint.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .onHover { model.hoveredPin = $0 ? item.id : (model.hoveredPin == item.id ? nil : model.hoveredPin) }
                    .contextMenu { menu(for: item) }
                    .help("⌥P — открепить, ⌥⌫ — удалить, правый клик — меню")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.horizontal, Spacing.m)
            .animation(Springs.gesture, value: model.pinned.map(\.id))
        }
        .frame(height: 38)
        .padding(.bottom, Spacing.xs)
    }

    private var list: some View {
        let results = model.results
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if results.isEmpty { empty }
                    ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                        ClipRow(result: r, index: i, selected: i == model.selection, store: model.store, opened: model.opened)
                            .id(r.id)
                            .onTapGesture {
                                model.selection = i
                                choose(r.item, model.action(for: NSEvent.modifierFlags.intersection([.option, .shift])))
                            }
                            .onHover { if $0 { model.selection = i } }
                            .contextMenu { menu(for: r.item) }
                    }
                }
                .padding(Spacing.s)
            }
            .onChange(of: model.selection) { _, s in
                if results.indices.contains(s) { proxy.scrollTo(results[s].id) }
            }
        }
    }

    @ViewBuilder private func menu(for item: ClipItem) -> some View {
        Button("Копировать") { choose(item, .copy) }
        Button("Вставить") { choose(item, .paste) }
        Button("Вставить без форматирования") { choose(item, .pastePlain) }
        Divider()
        Button(item.pin == nil ? "Закрепить" : "Открепить") { pin(item) }
        Button("Удалить", role: .destructive) { delete(item) }
    }

    private var empty: some View {
        VStack(spacing: Spacing.s) {
            Image(systemName: model.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass").font(.system(size: 26)).foregroundStyle(Palette.textSecondary)
            Text(model.query.isEmpty ? "История пуста — скопируй что-нибудь" : "Ничего не найдено")
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.top, 120)
    }

    private func confirm(_ scope: ClipPanelModel.ClearScope) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "trash").foregroundStyle(Palette.danger)
            Text(scope == .all ? "Очистить всю историю, вместе с закреплённым?" : "Очистить историю? Закреплённое останется")
                .font(Typo.caption).foregroundStyle(Palette.textPrimary)
            Spacer()
            KeyHint("↩ да"); KeyHint("Esc нет")
        }
        .padding(Spacing.m)
        .background(Palette.panelSolid, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.danger.opacity(0.5)))
        .padding(Spacing.s)
    }

    private var footer: some View {
        let pasteDefault = ClipPrefs.pasteByDefault
        return HStack(spacing: 10) {
            hint("↩", pasteDefault ? "Вставка" : "Копия")
            hint("⌥↩", pasteDefault ? "Копия" : "Вставка")
            hint("⌥⇧↩", "Без формата")
            hint("⌥P", "Закрепить")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: 36)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            KeyHint(key).fixedSize()
            Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
        }
    }
}

/// Строка истории: значок типа, одна строка с подсветкой совпадений, источник и время, клавиша ⌘1–⌘9.
struct ClipRow: View {
    let result: ClipSearch.Result
    let index: Int
    let selected: Bool
    let store: ClipboardStore
    let opened: Date
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var item: ClipItem { result.item }
    private var tint: Color { ModuleColor.clipboard.color }

    var body: some View {
        HStack(spacing: Spacing.s + 2) {
            ClipThumb(item: item, store: store)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlighted)
                    .font(Typo.body)
                    .foregroundStyle(selected ? Palette.selectionText : Palette.textPrimary)
                    .lineLimit(1)
                Text(meta).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            if let pin = item.pin {
                KeyHint("⌘\(pin.uppercased())")
            } else if index < 9 {
                KeyHint("⌘\(index + 1)")
            }
        }
        .padding(.horizontal, Spacing.s + 2)
        .frame(height: 46)
        .background(selected ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .contentShape(Rectangle())
        .animation(Springs.control, value: selected)
        // Каскад при открытии: строки проявляются сверху вниз за ~120 мс.
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 6)
        .onAppear {
            let recent = Date().timeIntervalSince(opened) < 0.3
            withAnimation(.easeOut(duration: 0.18).delay(recent ? Double(min(index, 10)) * 0.012 : 0)) { appeared = true }
        }
    }

    private var highlighted: AttributedString {
        let line = item.title.replacingOccurrences(of: "\n", with: " ⏎ ")
        guard !result.ranges.isEmpty, line == item.title else { return AttributedString(line) }
        var a = AttributedString(item.title)
        for r in result.ranges {
            if let lower = AttributedString.Index(r.lowerBound, within: a), let upper = AttributedString.Index(r.upperBound, within: a) {
                a[lower..<upper].font = .system(size: 13, weight: .bold)
                a[lower..<upper].foregroundColor = tint
            }
        }
        return a
    }

    private var meta: String {
        var parts: [String] = []
        if let app = item.app, let name = AppNames.name(for: app) { parts.append(name) }
        parts.append(RelativeTime.string(item.lastCopiedAt))
        if item.copies > 1 { parts.append("×\(item.copies)") }
        return parts.joined(separator: " · ")
    }
}

/// Значок записи: миниатюра картинки, образец цвета, значок файла или приложения-источника.
struct ClipThumb: View {
    let item: ClipItem
    let store: ClipboardStore

    var body: some View {
        Group {
            switch item.kind {
            case .image:
                if let img = Thumbnails.image(for: item, store: store) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else { symbol("photo") }
            case .color:
                RoundedRectangle(cornerRadius: 6).fill(Color(hexString: item.title) ?? .gray)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.panelBorder))
                    .padding(4)
            case .file:
                if let img = Thumbnails.fileIcon(for: item, store: store) { Image(nsImage: img).resizable() } else { symbol("doc") }
            case .link: symbol("link")
            case .rich: appOr("textformat")
            case .text: appOr("text.alignleft")
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder private func appOr(_ s: String) -> some View {
        if ClipPrefs.showAppIcons, let app = item.app, let icon = AppNames.icon(for: app) {
            Image(nsImage: icon).resizable()
        } else { symbol(s) }
    }

    private func symbol(_ s: String) -> some View {
        Image(systemName: s).font(.system(size: 13, weight: .semibold)).foregroundStyle(ModuleColor.clipboard.color)
            .frame(width: 28, height: 28).background(ModuleColor.clipboard.color.opacity(0.18))
    }
}

/// Превью: полный текст или картинка, источник, сколько раз и когда копировали.
struct PreviewCard: View {
    let item: ClipItem
    let store: ClipboardStore

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if item.kind == .image, let img = Thumbnails.image(for: item, store: store) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 150)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.tile))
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
        .background(Palette.panelSolid, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.panelBorder))
        .shadow(color: .black.opacity(0.4), radius: 12, y: -4)
        .padding(Spacing.s)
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
        if let app = item.app, let name = AppNames.name(for: app) { p.append("Из «\(name)»") }
        if let size = item.imageSize { p.append("\(Int(size.width))×\(Int(size.height))") }
        p.append(item.copies == 1 ? "скопировано 1 раз" : "скопировано \(item.copies) \(ModuleRegistry.plural(item.copies, "раз", "раза", "раз"))")
        p.append("впервые \(item.firstCopiedAt.formatted(date: .abbreviated, time: .shortened))")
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

enum Thumbnails {
    private static let cache = NSCache<NSNumber, NSImage>()

    static func image(for item: ClipItem, store: ClipboardStore) -> NSImage? {
        if let i = cache.object(forKey: NSNumber(value: item.id)) { return i }
        guard let data = store.contents(of: item).first(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue })?.data,
              let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: NSNumber(value: item.id))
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
        f.locale = Locale(identifier: "ru_RU")
        f.unitsStyle = .short
        return f
    }()

    static func string(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 30 ? "только что" : f.localizedString(for: date, relativeTo: Date())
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
