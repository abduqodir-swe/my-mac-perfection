import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

extension KeyboardShortcuts.Name {
    /// Панель истории буфера. По умолчанию ⇧⌘C.
    public static let clipboardHistory = Self("clipboard.history", default: .init(.c, modifiers: [.command, .shift]))
    /// Вставить текущий буфер без форматирования — в любом приложении.
    public static let pastePlain = Self("clipboard.pastePlain")
}

/// Модуль «Буфер»: история текста, картинок и файлов, панель по хоткею, поиск, закрепление, вставка без форматирования,
/// чистка ссылок от трекинга.
public final class ClipboardModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "clipboard", name: String(localized: "Буфер"),
        summary: String(localized: "История буфера: поиск, закрепление, вставка"),
        symbol: "doc.on.clipboard", color: .clipboard, permissions: [.accessibility])

    let store = ClipboardStore()
    private lazy var monitor = ClipboardMonitor(store: store)
    private lazy var panel = ClipboardPanelController(store: store, monitor: monitor)
    private var running = false
    private static var hotkeysRegistered = false

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        running = true
        monitor.start()
        // История не открылась из-за повреждённой базы: старый файл сохранён, начата новая — говорим об этом.
        if store.recoveredFrom != nil {
            store.recoveredFrom = nil
            Toasts.shared.show(String(localized: "База буфера была повреждена: начата новая, старый файл сохранён рядом"),
                               symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
        }
        if !Self.hotkeysRegistered {
            Self.hotkeysRegistered = true
            KeyboardShortcuts.onKeyDown(for: .clipboardHistory) { [weak self] in
                guard let self, self.running else { return }
                self.panel.toggle()
            }
            KeyboardShortcuts.onKeyUp(for: .pastePlain) { [weak self] in
                guard let self, self.running else { return }
                self.pastePlainNow()
            }
            // Снимок закрыли крестиком — в истории его тоже не оставляем (и при выключенном потом модуле).
            NotificationCenter.default.addObserver(forName: .mmpForgetImage, object: nil, queue: .main) { [weak self] note in
                guard let png = note.object as? Data else { return }
                MainActor.assumeIsolated { self?.store.deleteImage(png) }
            }
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if ClipPrefs.clearOnQuit { self?.store.clear(includingPinned: false) } }
            }
        }
        Hotkeys.enable(hotkeys.map(\.name))
        return .running
    }

    public func deactivate() {
        running = false
        Hotkeys.disable(hotkeys.map(\.name))
        monitor.stop()
        panel.close()
    }

    public func settingsView() -> AnyView { AnyView(ClipboardSettingsView(module: self)) }

    public var quickActions: [QuickAction] {
        [QuickAction(id: "clipboard.open", title: String(localized: "Буфер"), symbol: "doc.on.clipboard", color: .clipboard,
                     hotkey: .clipboardHistory) { [weak self] in
            // Даём главному меню закрыться, потом открываем панель у курсора.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.panel.open() }
        }]
    }

    public var hotkeys: [HotkeyItem] {
        [HotkeyItem(.clipboardHistory, String(localized: "История буфера")), HotkeyItem(.pastePlain, String(localized: "Вставить без форматирования"))]
    }

    /// Для самопроверки.
    public func openPanel() { panel.open() }
    public var historyCount: Int { store.items.count }

    func pause(_ on: Bool) { ClipPrefs.d.set(on, for: "paused") }
    func skipNext() { monitor.skipNext() }

    /// Глобальная «вставка без форматирования»: временно кладём в буфер только текст, вставляем, возвращаем буфер.
    private func pastePlainNow() {
        let pb = NSPasteboard.general
        guard let text = pb.string(forType: .string) else { return }
        let saved = (pb.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        monitor.markOwnWrite()
        let mine = pb.changeCount
        InputHub.postKey(PasteKey.code, flags: .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            // За полсекунды пользователь мог скопировать своё — его копию не затираем.
            guard pb.changeCount == mine else { return }
            pb.clearContents()
            pb.writeObjects(saved)
            self?.monitor.markOwnWrite()
        }
    }

    fileprivate func clear(all: Bool) { store.clear(includingPinned: all) }

    /// Перенести историю из прежнего менеджера буфера. Чтение — в фоне (macOS может спросить о доступе).
    public func importLegacy() {
        let log = Log.logger("clipboard")
        Toasts.shared.show(String(localized: "Переношу историю…"), symbol: "arrow.down.doc", tint: ModuleColor.clipboard.color)
        Task {
            do {
                let records = try await Task.detached { try LegacyImport.read() }.value
                let limit = ClipPrefs.historySize
                let kept = try await self.store.importRecords(records, limit: limit)
                log.notice("Перенесено записей: \(kept) из \(records.count), лимит \(limit)")
                // Больше лимита история не держит: говорим честно, сколько осталось и почему не всё.
                let text = records.count > kept && records.filter({ $0.pin == nil }).count > limit
                    ? String(localized: "Перенесено \(kept) из \(records.count): лимит истории \(limit)")
                    : String(localized: "Перенесено: \(kept) записей", comment: "plural")
                Toasts.shared.show(text, symbol: "checkmark.circle.fill", tint: Palette.success)
            } catch {
                log.error("Перенос не удался: \(error.localizedDescription, privacy: .public)")
                Toasts.shared.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
            }
        }
    }
}

// MARK: - Место появления панели

struct PanelPosition {
    let id: String
    let title: String
    /// Где панель на мини-экране: доли ширины и высоты от верхнего левого угла.
    let spot: UnitPoint

    static let all: [PanelPosition] = [
        .init(id: "cursor", title: String(localized: "У курсора"), spot: UnitPoint(x: 0.42, y: 0.42)),
        .init(id: "topRight", title: String(localized: "Справа сверху"), spot: .topTrailing),
        .init(id: "topLeft", title: String(localized: "Слева сверху"), spot: .topLeading),
        .init(id: "bottomRight", title: String(localized: "Справа снизу"), spot: .bottomTrailing),
        .init(id: "bottomLeft", title: String(localized: "Слева снизу"), spot: .bottomLeading),
        .init(id: "center", title: String(localized: "По центру"), spot: .center),
    ]
}

/// Мини-экран: где появится панель. Клик по углу или центру выбирает место.
struct PositionPreview: View {
    @Binding var position: String
    let tint: Color

    var body: some View {
        let w: CGFloat = 96, h: CGFloat = 62, pw: CGFloat = 26, ph: CGFloat = 22, pad: CGFloat = 5
        let current = PanelPosition.all.first { $0.id == position } ?? PanelPosition.all[0]
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.fill)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.panelBorder))
            // Менюбар.
            Rectangle().fill(Palette.fillStrong).frame(height: 5).clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
            // Точки-цели: углы и центр, клик выбирает.
            ForEach(PanelPosition.all.filter { $0.id != "cursor" }, id: \.id) { p in
                Circle().fill(Palette.textSecondary.opacity(0.35)).frame(width: 5, height: 5)
                    .position(x: pad + pw / 2 + (w - 2 * pad - pw) * p.spot.x, y: 5 + pad + ph / 2 + (h - 5 - 2 * pad - ph) * p.spot.y)
                    .onTapGesture { withAnimation(Springs.gesture) { position = p.id } }
            }
            if position == "cursor" {
                Image(systemName: "cursorarrow").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.textPrimary)
                    .position(x: w * 0.42 - 3, y: h * 0.42 - 4)
            }
            // Сама панель.
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(tint.opacity(0.85))
                .frame(width: pw, height: ph)
                .position(x: pad + pw / 2 + (w - 2 * pad - pw) * current.spot.x, y: 5 + pad + ph / 2 + (h - 5 - 2 * pad - ph) * current.spot.y)
                .animation(Springs.gesture, value: position)
        }
        .frame(width: w, height: h)
        .accessibilityElement()
        .accessibilityLabel("Панель появится: \(current.title)")
    }
}

// MARK: - Настройки

struct ClipboardSettingsView: View {
    let module: ClipboardModule
    private var tint: Color { ModuleColor.clipboard.color }

    @AppStorage(ClipPrefs.key("historySize")) private var size = 200
    @AppStorage(ClipPrefs.key("paused")) private var paused = false
    @AppStorage(ClipPrefs.key("pasteByDefault")) private var pasteByDefault = false
    @AppStorage(ClipPrefs.key("plainByDefault")) private var plainByDefault = false
    @AppStorage(ClipPrefs.key("storeText")) private var storeText = true
    @AppStorage(ClipPrefs.key("storeImages")) private var storeImages = true
    @AppStorage(ClipPrefs.key("storeFiles")) private var storeFiles = true
    @AppStorage(ClipPrefs.key("sortBy")) private var sortBy = "lastCopied"
    @AppStorage(ClipPrefs.key("pinsAtTop")) private var pinsAtTop = true
    @AppStorage(ClipPrefs.key("searchMode")) private var searchMode = "exact"
    @AppStorage(ClipPrefs.key("position")) private var position = "cursor"
    @AppStorage(ClipPrefs.key("previewDelay")) private var previewDelay = 1.5
    @AppStorage(ClipPrefs.key("cleanLinks")) private var cleanLinks = true
    @AppStorage(ClipPrefs.key("copyToast")) private var copyToast = true
    @AppStorage(ClipPrefs.key("clearOnQuit")) private var clearOnQuit = false
    @AppStorage(ClipPrefs.key("showAppIcons")) private var showAppIcons = true
    @AppStorage(ClipPrefs.key("onlyListedApps")) private var onlyListed = false
    @State private var ignoredApps: [String] = ClipPrefs.ignoredApps

    var body: some View {
        Group {
            SettingsSection(String(localized: "Панель")) {
                Row(String(localized: "Открыть историю"), subtitle: String(localized: "\(module.historyCount) записей", comment: "plural")) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        KeyboardShortcuts.Recorder(for: .clipboardHistory) { _ in Hotkeys.settle([.clipboardHistory]) }
                        Button("Открыть") { module.openPanel() }.buttonStyle(.secondary)
                    }
                }
                Row(String(localized: "Где открывать"), subtitle: String(localized: "На экране с курсором")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.m) {
                        PositionPreview(position: $position, tint: Palette.accent)
                        Picker("", selection: $position) {
                            ForEach(PanelPosition.all, id: \.id) { Text($0.title).tag($0.id) }
                        }
                        .pickerStyle(.menu).labelsHidden().frame(width: 160)
                    }
                }
                Row(String(localized: "Вставлять по ↩"), subtitle: String(localized: "Иначе ↩ копирует, ⌥↩ вставляет")) { EmptyView() } trailing: { toggle($pasteByDefault) }
                Row(String(localized: "Вставлять без форматирования")) { EmptyView() } trailing: { toggle($plainByDefault) }
                Row(String(localized: "Задержка превью")) { EmptyView() } trailing: {
                    Picker("", selection: $previewDelay) {
                        Text("0,5 с").tag(0.5); Text("1,5 с").tag(1.5); Text("3 с").tag(3.0); Text("Выкл").tag(0.0)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                }
                Row(String(localized: "Значки приложений")) { EmptyView() } trailing: { toggle($showAppIcons) }
            }
            SettingsSection(String(localized: "История")) {
                Row(String(localized: "Хранить записей")) { EmptyView() } trailing: {
                    Picker("", selection: $size) {
                        ForEach([50, 200, 500, 1000, 5000], id: \.self) { Text("\($0)").tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 260)
                }
                Row(String(localized: "Сохранять")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.s) {
                        Toggle("Текст", isOn: $storeText); Toggle("Картинки", isOn: $storeImages); Toggle("Файлы", isOn: $storeFiles)
                    }.toggleStyle(.checkbox).font(Typo.caption)
                }
                Row(String(localized: "Сортировка")) { EmptyView() } trailing: {
                    seg($sortBy, [("lastCopied", String(localized: "Последние")), ("firstCopied", String(localized: "Первые")), ("copies", String(localized: "Частые"))], width: 280)
                }
                Row(String(localized: "Закреплённые")) { EmptyView() } trailing: {
                    Picker("", selection: $pinsAtTop) { Text("Сверху").tag(true); Text("Снизу").tag(false) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 160)
                }
                Row(String(localized: "Поиск")) { EmptyView() } trailing: {
                    seg($searchMode, [("exact", String(localized: "Точный")), ("fuzzy", String(localized: "Нечёткий")), ("regexp", "Regex"), ("mixed", String(localized: "Смешанный"))], width: 340)
                }
                Row(String(localized: "Очищать при выходе"), subtitle: String(localized: "Закреплённое остаётся")) { EmptyView() } trailing: { toggle($clearOnQuit) }
                if LegacyImport.isAvailable {
                    Row(String(localized: "Перенести историю"), subtitle: String(localized: "Из прежнего менеджера буфера")) {
                        EmptyView()
                    } trailing: {
                        Button("Перенести") { module.importLegacy() }.buttonStyle(.secondary)
                    }
                }
                Row(String(localized: "Очистить историю")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.s) {
                        InfoButton(String(localized: "В панели: ⌥⌘⌫ очищает историю, ⇧⌥⌘⌫ вместе с закреплённым."))
                        Button("Кроме закреплённого") { module.clear(all: false) }.buttonStyle(.secondary)
                        Button("Всё") { module.clear(all: true) }.buttonStyle(.danger)
                    }
                }
            }
            SettingsSection(String(localized: "Дополнительно")) {
                Row(String(localized: "Показывать «Скопировано»")) { EmptyView() } trailing: { toggle($copyToast) }
                Row(String(localized: "Чистить ссылки от трекинга")) { EmptyView() } trailing: { toggle($cleanLinks) }
                Row(String(localized: "Вставка без форматирования"), subtitle: String(localized: "Работает в любом приложении")) { EmptyView() } trailing: {
                    KeyboardShortcuts.Recorder(for: .pastePlain) { _ in Hotkeys.settle([.pastePlain]) }
                }
            }
            SettingsSection(String(localized: "Конфиденциальность"), footer: String(localized: "Пароли и временные копии не сохраняются")) {
                Row(String(localized: "Пауза записи")) { EmptyView() } trailing: { toggle($paused) }
                Row(String(localized: "Пропустить следующую копию")) { EmptyView() } trailing: {
                    Button("Пропустить") { module.skipNext(); Toasts.shared.show(String(localized: "Следующая копия не сохранится"), symbol: "eye.slash", tint: tint) }
                        .buttonStyle(.secondary)
                }
                Row(onlyListed ? String(localized: "Записывать только из этих приложений") : String(localized: "Не записывать из приложений"),
                    subtitle: ignoredApps.isEmpty ? String(localized: "Список пуст") : ignoredApps.compactMap(AppNames.name(for:)).joined(separator: ", ")) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        Toggle("Только из списка", isOn: $onlyListed).toggleStyle(.checkbox).font(Typo.caption)
                        Button("Добавить…") { addApp() }.buttonStyle(.secondary)
                        if !ignoredApps.isEmpty { Button("Очистить") { setApps([]) }.buttonStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func toggle(_ b: Binding<Bool>) -> some View {
        Toggle("", isOn: b).toggleStyle(TintedToggleStyle()).labelsHidden()
    }

    private func seg(_ b: Binding<String>, _ options: [(String, String)], width: CGFloat) -> some View {
        Picker("", selection: b) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
            .pickerStyle(.segmented).labelsHidden().frame(width: width)
    }

    private func addApp() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        let ids = p.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        setApps(Array(Set(ignoredApps + ids)).sorted())
    }

    private func setApps(_ ids: [String]) {
        ignoredApps = ids
        ClipPrefs.d.set(ids, for: "ignoredApps")
    }
}
