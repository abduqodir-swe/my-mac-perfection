import AppKit
import Core
import SwiftUI

/// Окно очистки: одно на приложение. Пока открыто — у приложения значок в Dock.
final class CleanerWindow: NSObject, NSWindowDelegate {
    nonisolated deinit {}
    private var window: NSWindow?
    private var themeBinder: ThemeWindowBinder?
    let model = CleanerModel()
    var isOpen: Bool { window?.isVisible == true }
    var windowNumber: Int { window?.windowNumber ?? 0 }

    func open() {
        if let w = window {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let screen = NSScreen.underMouse ?? NSScreen.main
        let v = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: min(940, v.width * 0.9), height: min(640, v.height * 0.9))
        let w = NSWindow(contentRect: NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = String(localized: "Приложения")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 480)
        w.contentView = NSHostingView(rootView: ThemedRoot { CleanerView(model: model) })
        // Тема как у окна настроек: «Остров» тёмный, светлая и «Авто» по системе, «Стекло» прозрачное.
        themeBinder = ThemeWindowBinder(w) { w, theme in
            w.isOpaque = theme != .glass
            w.backgroundColor = switch theme {
            case .glass: .clear
            case .basic, .system: .windowBackgroundColor
            default: NSColor(Palette.panelSolid)
            }
        }
        w.delegate = self
        window = w
        model.resetFiles()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        model.scan()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        model.apps.stop()
        model.updates.stop()
        model.brew.stop()
        themeBinder = nil
        window = nil
        // Значок в Dock убираем, только если других обычных окон приложения не осталось (редактор снимков).
        DispatchQueue.main.async {
            let others = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            if !others { NSApp.setActivationPolicy(.accessory) }
        }
    }
}

/// Цвета разделов на полосе диска.
extension CleanCategory {
    var color: Color {
        switch self {
        case .dev: Color(hex: 0x4ADE80)
        case .caches: Color(hex: 0x60A5FA)
        case .large: Color(hex: 0xF5B04A)
        case .duplicates: Color(hex: 0xC084FC)
        }
    }
}

extension ThemeStyle {
    /// Линия между строками и панелями окна.
    var line: Color { systemControls ? Color(nsColor: .separatorColor) : Palette.panelBorder }
}

/// Акцент темы для галочек и выделения: свой в наших темах, системный в «Базовой» и «Системной»
/// (`ThemedRoot` ставит его как tint).
func accentOr(_ on: Bool, _ off: Color = Palette.textSecondary) -> AnyShapeStyle {
    on ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(off)
}

/// Фон карточки окна, как у `Card` в выбранной теме.
struct CardBackground: ViewModifier {
    @Environment(\.themeStyle) private var style

    func body(content: Content) -> some View {
        switch style {
        case .island:
            content.background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        case .basic, .native:
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            content.background(Color.primary.opacity(0.035), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        case .glass:
            content.liquidGlass(in: RoundedRectangle(cornerRadius: Radius.card + 2, style: .continuous))
        }
    }
}

extension View {
    func cardBackground() -> some View { modifier(CardBackground()) }
}

/// Где на экране окна иконки строк и Корзина — чтобы стайке было откуда и куда лететь.
private struct FrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func reportFrame(_ key: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: FrameKey.self, value: [key: g.frame(in: .named("clean"))]) })
    }
}

struct CleanerView: View {
    @Bindable var model: CleanerModel
    @State private var frames: [String: CGRect] = [:]
    @Environment(\.themeStyle) private var style

    var body: some View {
        HStack(spacing: 0) {
            switch style {
            case .island:
                Sidebar(model: model).frame(width: 232)
                    .background(Color(light: Color.black.opacity(0.035), dark: Color.white.opacity(0.035)).ignoresSafeArea())
                Rectangle().fill(style.line).frame(width: 1)
            case .basic, .native:
                Sidebar(model: model).frame(width: 232)
                    .background(BehindWindowMaterial(.sidebar).ignoresSafeArea())
                Rectangle().fill(style.line).frame(width: 1)
            case .glass:
                // Боковая панель — стеклянная плашка над размытыми обоями, как в настройках.
                Sidebar(model: model).frame(width: 232)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(8)
            }
            VStack(spacing: 0) {
                SectionContent(model: model)
                Rectangle().fill(style.line).frame(height: 1)
                BottomBar(model: model)
            }
        }
        .background {
            switch style {
            case .island: Palette.panelSolid.ignoresSafeArea()
            case .glass: Color.clear.liquidGlass(.clear, in: Rectangle()).ignoresSafeArea()
            case .basic, .native: Color.clear
            }
        }
        .foregroundStyle(Palette.textPrimary)
        .overlay { Flock(model: model, frames: frames).allowsHitTesting(false) }
        .coordinateSpace(.named("clean"))
        .onPreferenceChange(FrameKey.self) { frames = $0 }
        .alert("Закрыть приложения?", isPresented: Binding(get: { model.askQuit != nil }, set: { if !$0 { model.askQuit = nil } })) {
            Button("Закрыть и продолжить") { model.answerQuit(true) }
            if model.section != .apps { Button("Очистить без них") { model.answerQuit(false) } }
            Button("Отмена", role: .cancel) { model.answerQuit(nil) }
        } message: {
            Text("Сначала закроем: \((model.askQuit ?? []).joined(separator: ", ")).")
        }
    }
}

// MARK: Боковое меню

private struct Sidebar: View {
    @Bindable var model: CleanerModel
    @Environment(\.themeStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Приложения").font(Typo.panelTitle)
                .padding(.horizontal, 10).padding(.top, 44).padding(.bottom, 12)
            SectionLabel(String(localized: "Очистка")).padding(.horizontal, 6).padding(.bottom, 4)
            item(.overview, String(localized: "Обзор"), "gauge.with.dots.needle.33percent", size: model.total(model.items), busy: model.scanning)
            ForEach(CleanerModel.categories) { c in
                item(.category(c), c.title, c.symbol, size: model.total(model.items(in: c)), busy: model.isScanning(c))
            }
            Rectangle().fill(style.line).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 10)
            item(.apps, String(localized: "Удаление"), "square.grid.2x2", size: 0, busy: model.apps.loading && !model.apps.loaded,
                 count: model.apps.loaded ? model.apps.apps.count : nil)
            item(.updates, String(localized: "Обновления"), "arrow.down.circle", size: 0, busy: model.updates.loading,
                 count: model.updates.loaded ? model.updates.appItems.count : nil)
            item(.brew, "Homebrew", "mug", size: 0, busy: model.brew.loading && !model.brew.loaded,
                 count: model.brew.loaded ? model.brew.shown.count : nil)
            Spacer()
        }
        .padding(.horizontal, 10)
    }

    private func item(_ s: CleanSection, _ title: String, _ symbol: String, size: Int64, busy: Bool, count: Int? = nil) -> some View {
        let on = model.section == s
        return Button {
            withAnimation(Springs.control) { model.section = s }
        } label: {
            HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
            .foregroundStyle(accentOr(on))
        Text(title).font(Typo.body).lineLimit(1)
        Spacer(minLength: 4)
        if busy && size == 0 {
            ProgressView().controlSize(.mini)
        } else {
            Text(count.map(String.init) ?? (size > 0 ? Bytes.text(size) : "—")).font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                .contentTransition(.numericText())
        }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Palette.fillStrong : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Содержимое

private struct SectionContent: View {
    @Bindable var model: CleanerModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            header
            if ![.apps, .updates, .brew].contains(model.section) { DiskBar(model: model) }
            switch model.section {
            case .overview: Overview(model: model)
            case let .category(c): ItemList(model: model, category: c, list: model.items(in: c))
            case .apps: AppsSection(model: model)
            case .updates: UpdatesSection(updates: model.updates)
            case .brew: BrewSection(brew: model.brew)
            }
        }
        .padding(.horizontal, Spacing.xxl).padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var title: String {
        switch model.section {
        case .overview: String(localized: "Обзор")
        case let .category(c): c.title
        case .apps: String(localized: "Удаление")
        case .updates: String(localized: "Обновления")
        case .brew: "Homebrew"
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Typo.windowTitle)
            if busy {
                Text("Ищу…").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button {
                switch model.section {
                case .apps: model.apps.load()
                case .updates: model.updates.load(refresh: true)
                case .brew: model.brew.load()
                default: model.scan()
                }
            } label: {
                Label("Искать заново", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.secondary)
            .disabled(busy || model.cleaning)
        }
    }

    private var busy: Bool {
        switch model.section {
        case .overview: model.scanning || model.filesState == .scanning
        case let .category(c): model.isScanning(c)
        case .apps: model.apps.loading
        case .updates: model.updates.loading || model.updates.running
        case .brew: model.brew.loading || model.brew.busy != nil
        }
    }
}

/// Диск: занято и свободно, полоса по разделам с легендой.
private struct DiskBar: View {
    let model: CleanerModel
    /// Занято не нашими разделами и свободно — нейтральные, видны и на светлом.
    private let other = Color(light: Color.black.opacity(0.22), dark: Color.white.opacity(0.28))
    private let free = Color(light: Color.black.opacity(0.07), dark: Color.white.opacity(0.08))

    var body: some View {
        let total = max(model.disk.total, 1)
        let used = max(total - model.disk.free, 0)
        let parts = CleanerModel.categories.map { ($0, model.total(model.items(in: $0))) }
        let found = parts.reduce(0) { $0 + $1.1 }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Macintosh HD").font(Typo.body)
                Spacer()
                Text("Занято \(Bytes.text(used)) из \(Bytes.text(total)) · свободно \(Bytes.text(model.disk.free))")
                    .font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                    .contentTransition(.numericText())
            }
            GeometryReader { g in
                let w = g.size.width
                HStack(spacing: 0) {
                    ForEach(parts, id: \.0) { c, size in
                        Rectangle().fill(c.color).frame(width: w * CGFloat(size) / CGFloat(total))
                    }
                    Rectangle().fill(other).frame(width: max(w * CGFloat(used - found) / CGFloat(total), 0))
                    Spacer(minLength: 0)
                }
                .frame(height: 10)
                .background(free)
                .clipShape(Capsule())
                .animation(Springs.panel, value: found)
            }
            .frame(height: 10)
            HStack(spacing: 14) {
                ForEach(parts.filter { $0.1 > 0 }, id: \.0) { c, size in legend(c.color, "\(c.title) \(Bytes.text(size))") }
                legend(other, String(localized: "Остальное"))
                legend(free, String(localized: "Свободно"))
            }
        }
        .padding(Spacing.m)
        .cardBackground()
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 7, height: 7)
            Text(t).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Обзор: один список, строка на раздел — сколько найдено, сколько выбрано.
private struct Overview: View {
    @Bindable var model: CleanerModel
    @Environment(\.themeStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(Array(CleanerModel.categories.enumerated()), id: \.element) { i, c in
                    if i > 0 {
                        // Разделитель от названия: точка слева остаётся сплошной колонкой.
                        Rectangle().fill(style.line).frame(height: 1).padding(.leading, Spacing.m + 8 + 12)
                    }
                    row(c)
                }
            }
            .cardBackground()
            Spacer()
        }
    }

    private func row(_ c: CleanCategory) -> some View {
        let list = model.items(in: c)
        return Button {
            withAnimation(Springs.control) { model.section = .category(c) }
        } label: {
            HStack(spacing: 12) {
                Circle().fill(c.color).frame(width: 8, height: 8).reportFrame("cat:" + c.rawValue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(Typo.body)
                    if let note = note(c, list) {
                        Text(note).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Text(list.isEmpty ? "—" : Bytes.text(model.total(list))).font(Typo.numeric).contentTransition(.numericText())
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            }
            .padding(.horizontal, Spacing.m).frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Подпись под разделом: идёт поиск, ещё не искали или выбрано не всё. Иначе ничего.
    private func note(_ c: CleanCategory, _ list: [CleanItem]) -> String? {
        if model.isScanning(c) { return String(localized: "Ищу…") }
        if list.isEmpty {
            return (c == .large || c == .duplicates) && model.filesState == .idle ? String(localized: "Ещё не искали") : nil
        }
        let picked = model.selectedTotal(list), total = model.total(list)
        return picked < total ? String(localized: "Выбрано \(Bytes.text(picked)) из \(Bytes.text(total))") : nil
    }
}

/// Список — он же предпросмотр: галочка, что это, почему можно, метка, размер.
private struct ItemList: View {
    @Bindable var model: CleanerModel
    let category: CleanCategory
    let list: [CleanItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if (category == .large || category == .duplicates) && !model.denied.isEmpty {
                DeniedNote(folders: model.denied)
            }
            if !list.isEmpty || category == .large {
                let all = !list.isEmpty && list.allSatisfy { model.selected.contains($0.id) }
                HStack {
                    Text("\(list.count) · \(Bytes.text(model.total(list)))").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    if category == .large {
                        Menu("От \(Bytes.text(model.largeMin))") {
                            ForEach(CleanerModel.largeChoices, id: \.self) { v in
                                Button("От \(Bytes.text(v))") { model.largeMin = v }
                            }
                        }
                        .menuStyle(.borderlessButton).fixedSize().font(Typo.caption)
                    }
                    Spacer()
                    Button(all ? String(localized: "Снять всё") : String(localized: "Выбрать всё")) { model.setAll(list, on: !all) }
                        .buttonStyle(.plain).font(Typo.caption).foregroundStyle(.tint)
                }
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(list) { item in ItemRow(model: model, item: item) }
                }
                .animation(Springs.panel, value: list.map(\.id))
            }
            .overlay {
                if list.isEmpty {
                    Text(model.isScanning(category) ? (category == .duplicates ? String(localized: "Сравниваю файлы…") : String(localized: "Ищу…")) : String(localized: "Здесь чисто"))
                        .font(Typo.body).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }
}

private struct ItemRow: View {
    @Bindable var model: CleanerModel
    let item: CleanItem
    @State private var hover = false

    var body: some View {
        let on = model.selected.contains(item.id)
        let label = model.label(for: item)
        Button {
            model.toggle(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15)).foregroundStyle(accentOr(on))
                RowIcon(item: item, icon: label.icon)
                    .opacity(model.flying.contains { $0.id == item.id } ? 0 : 1)
                    .reportFrame(item.id)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label.name).font(Typo.body).lineLimit(1)
                    Text(item.reason).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                .help(item.urls.map { SafePaths.short($0.path) }.prefix(12).joined(separator: "\n"))
                Spacer(minLength: 8)
                if item.safety != .safe { ReviewBadge() }
                Text(Bytes.text(item.size)).font(Typo.numeric).frame(width: 76, alignment: .trailing)
            }
            .padding(.horizontal, 10).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? Palette.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .contextMenu {
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.urls.prefix(20).map { $0 }) }
            if item.category == .duplicates {
                Menu("Оставить") {
                    ForEach(item.copies, id: \.self) { u in
                        Button(SafePaths.short(u.path)) { model.keep(item, u) }
                    }
                }
            }
            Button("Больше не показывать") { withAnimation(Springs.panel) { model.hide(item) } }
        }
    }
}

/// Метка только у того, что стоит проверить; безопасное идёт без метки.
private struct ReviewBadge: View {
    var body: some View {
        Text("Проверь").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.warning)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill(Palette.warning.opacity(0.15)))
    }
}

// MARK: Низ окна

private struct BottomBar: View {
    @Bindable var model: CleanerModel

    var body: some View {
        let sum = model.selectedTotal(model.items)
        HStack(spacing: Spacing.m) {
            if let r = model.undoable {
                Button("Отменить прошлую очистку · \(Bytes.text(r.size))") { Task { await model.undo() } }
                    .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .disabled(model.cleaning)
            }
            if let m = model.message {
                Text(m).font(Typo.caption).foregroundStyle(model.messageIsWarning ? Palette.warning : Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            // Корзина — там, где что-то в неё уходит (очистка, удаление приложений). Одна тихая подпись.
            if model.section != .updates && model.section != .brew {
                HStack(spacing: 5) {
                    Image(systemName: model.landed > 0 ? "trash.fill" : "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(accentOr(!model.flying.isEmpty))
                        .symbolEffect(.bounce.down, value: model.landed)
                        .reportFrame("trash")
                    if let f = model.freed {
                        FreedCounter(bytes: f).id(f)
                    } else {
                        Text("Уйдёт в Корзину").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            if model.section == .brew {
                EmptyView()
            } else if model.section == .updates {
                let u = model.updates
                let n = u.chosenItems.count
                Button {
                    u.start()
                } label: {
                    if u.running {
                        ProgressView().controlSize(.small).frame(width: 120)
                    } else {
                        Text(n > 0 ? String(localized: "Обновить · \(n)") : String(localized: "Нечего обновлять"))
                    }
                }
                .buttonStyle(CleanButtonStyle())
                .disabled(n == 0 || u.running || u.loading)
            } else if model.section == .apps {
                let a = model.apps
                let ready = a.selected != nil && !a.chosenLeftovers.isEmpty && !a.finding && !model.cleaning
                Button {
                    model.uninstall()
                } label: {
                    if model.cleaning {
                        ProgressView().controlSize(.small).frame(width: 120)
                    } else if let app = a.selected, !a.chosenLeftovers.isEmpty {
                        Text(a.removesApp ? String(localized: "Удалить \(app.name) · \(Bytes.text(a.chosenSize))") : String(localized: "Убрать хвосты · \(Bytes.text(a.chosenSize))"))
                    } else {
                        Text("Удалить приложение")
                    }
                }
                .buttonStyle(CleanButtonStyle())
                .disabled(!ready)
            } else {
                Button {
                    model.freed = nil
                    model.message = nil
                    model.clean()
                } label: {
                    if model.cleaning {
                        ProgressView().controlSize(.small).frame(width: 120)
                    } else {
                        Text(sum > 0 ? String(localized: "Очистить \(Bytes.text(sum))") : String(localized: "Нечего очищать")).contentTransition(.numericText())
                    }
                }
                .buttonStyle(CleanButtonStyle())
                .disabled(sum == 0 || model.scanning || model.cleaning)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, Spacing.xxl).frame(height: 60)
        .alert("Удалить насовсем?", isPresented: Binding(get: { model.askPermanent != nil }, set: { if !$0 { model.askPermanent = nil } })) {
            Button("Удалить", role: .destructive) { model.confirmPermanent() }
            Button("Отмена", role: .cancel) { model.askPermanent = nil }
        } message: {
            Text("Они не попадут в Корзину: \((model.askPermanent ?? []).joined(separator: ", ")).")
        }
    }
}

/// Главная кнопка окна: акцентная, когда её можно нажать, нейтральная и приглушённая, когда нельзя.
/// Доступность берёт из `.disabled(…)` на кнопке.
private struct CleanButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CleanButton(configuration: configuration) }
}

private struct CleanButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.themeStyle) private var style

    var body: some View {
        if enabled {
            PrimaryButtonStyle().makeBody(configuration: configuration)
        } else if style.systemControls {
            // Родная кнопка сама приглушается, когда выключена.
            SecondaryButtonStyle().makeBody(configuration: configuration)
        } else {
            configuration.label
                .font(Typo.body)
                .foregroundStyle(Palette.textSecondary.opacity(0.8))
                .padding(.horizontal, Spacing.l).frame(height: 30)
                .background(Palette.fill, in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
        }
    }
}

/// «Освобождено 2,3 ГБ» — сумма набегает цифрами.
private struct FreedCounter: View {
    let bytes: Int64
    @State private var shown: Int64 = 0

    var body: some View {
        // Не «освобождено»: место вернётся, когда Корзину очистят.
        Text("Убрано в Корзину \(Bytes.text(shown))")
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(Palette.textPrimary)
            .contentTransition(.numericText(value: Double(shown)))
            .task {
                let steps = 24
                for i in 1...steps {
                    try? await Task.sleep(for: .milliseconds(38))
                    let t = Double(i) / Double(steps)
                    let eased = 1 - pow(1 - t, 3)
                    withAnimation(.snappy(duration: 0.12)) { shown = Int64(Double(bytes) * eased) }
                }
            }
    }
}

/// Значок строки: иконка приложения; у больших файлов и дубликатов — значок файла из Finder;
/// иначе простой символ без плитки.
private struct RowIcon: View {
    let item: CleanItem
    let icon: NSImage?

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
        } else if item.category == .large || item.category == .duplicates, let url = item.urls.first {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
        } else {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary)
                .frame(width: 24, height: 24)
        }
    }

    private var symbol: String {
        if case .simDevice = item.action { return "iphone" }
        if case .simRuntime = item.action { return "square.stack.3d.up" }
        return item.category.symbol
    }
}

/// Стайка: иконки выбранных строк по дуге слетают в Корзину внизу, уменьшаясь; друг за другом.
private struct Flock: View {
    let model: CleanerModel
    let frames: [String: CGRect]

    var body: some View {
        ZStack {
            if let to = frames["trash"] {
                let shown = Array(model.flying.compactMap { item -> (CleanItem, CGRect)? in
                    guard let f = frames[item.id] ?? frames["cat:" + item.category.rawValue] else { return nil }
                    return (item, f)
                }.prefix(16).enumerated())
                ForEach(shown, id: \.element.0.id) { i, pair in
                    FlyingIcon(item: pair.0, icon: model.label(for: pair.0).icon, from: CGPoint(x: pair.1.midX, y: pair.1.midY),
                               to: CGPoint(x: to.midX, y: to.midY), delay: Double(i) * 0.035)
                }
                .id(model.flightID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FlyingIcon: View {
    let item: CleanItem
    let icon: NSImage?
    let from: CGPoint
    let to: CGPoint
    let delay: Double
    @State private var t: CGFloat = 0

    var body: some View {
        RowIcon(item: item, icon: icon)
            .modifier(Arc(t: t, from: from, to: to))
            .onAppear {
                withAnimation(.timingCurve(0.45, 0, 0.85, 0.6, duration: 0.6).delay(delay)) { t = 1 }
            }
    }
}

/// Полёт по кривой Безье: вверх-вбок, потом вниз в Корзину; к концу меньше и прозрачнее.
private struct Arc: ViewModifier, Animatable {
    var t: CGFloat
    let from: CGPoint
    let to: CGPoint

    nonisolated var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        let c = CGPoint(x: from.x + (to.x - from.x) * 0.35, y: min(from.y, to.y) - 90)
        let u = 1 - t
        let p = CGPoint(x: u * u * from.x + 2 * u * t * c.x + t * t * to.x,
                        y: u * u * from.y + 2 * u * t * c.y + t * t * to.y)
        content
            .scaleEffect(1 - 0.62 * t)
            .rotationEffect(.degrees(Double(t) * 24))
            .opacity(t > 0.9 ? Double((1 - t) * 10) : 1)
            .position(p)
    }
}

/// macOS не пустила в папки — как разрешить.
private struct DeniedNote: View {
    let folders: [String]

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "lock.fill").foregroundStyle(Palette.warning)
            Text("Нет доступа: \(folders.joined(separator: ", "))")
                .font(Typo.caption).lineLimit(2)
            Spacer()
            Button("Разрешить") {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                    NSWorkspace.shared.open(u)
                }
            }
            .buttonStyle(.secondary)
        }
        .padding(Spacing.m)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.warning.opacity(0.12)))
    }
}
