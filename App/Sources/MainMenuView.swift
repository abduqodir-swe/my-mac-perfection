import Core
import KeyboardShortcuts
import SwiftUI

/// Главное меню — пульт под иконкой в менюбаре. Два вида на выбор («Обзор» → «Главное меню»):
/// «Пульт» — всё на одном экране, «Две вкладки» — действия и система раздельно.
/// Действие с вариантами («Снимок») и список модулей открываются страницей внутри меню; Esc — назад.
struct MainMenuView: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    @AppStorage(MainMenuLayout.key) private var layoutRaw = MainMenuLayout.console.rawValue
    @AppStorage("mainMenu.tab") private var tabRaw = MenuTab.actions.rawValue
    @State private var page: MenuPage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layout: MainMenuLayout { MainMenuLayout(rawValue: layoutRaw) ?? .console }

    var body: some View {
        ZStack(alignment: .top) {
            if let page {
                subpage(page)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                                     removal: .move(edge: .trailing).combined(with: .opacity)))
            } else {
                root
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                                     removal: .move(edge: .leading).combined(with: .opacity)))
            }
        }
        .padding(Spacing.m)
        .frame(width: 340)
        .clipped()
        .environment(\.mainMenuLayout, layout)
        // На странице Esc — назад (кнопка «Назад» с Esc), а не закрыть меню.
        .onChange(of: page) { _, p in FloatingPanelController.current?.closesOnEscape = p == nil }
        .onDisappear { FloatingPanelController.current?.closesOnEscape = true }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mainMenuDebugPage)) { n in
            let id = n.object as? String ?? ""
            if id == "modules" { open(.modules) } else if let a = actions.first(where: { $0.id == id }) { open(.options(a)) } else { open(nil) }
        }
        #endif
    }

    private func open(_ p: MenuPage?) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : Springs.panel) { page = p }
    }

    // MARK: Корень

    @ViewBuilder private var root: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            MenuHeader(registry: registry, launchGuard: launchGuard, compactButtons: layout == .tabs)
            MenuNotices(registry: registry, launchGuard: launchGuard)
            switch layout {
            case .console:
                ActionTiles(actions: actions) { open(.options($0)) }
                cards
                MenuNavRow(symbol: "puzzlepiece.extension", title: String(localized: "Модули"), value: moduleCount) { open(.modules) }
            case .tabs:
                MenuTabs(selection: Binding(get: { MenuTab(rawValue: tabRaw) ?? .actions }, set: { tabRaw = $0.rawValue }))
                if MenuTab(rawValue: tabRaw) == .system {
                    cards
                    MenuNavRow(symbol: "puzzlepiece.extension", title: String(localized: "Модули"), value: moduleCount) { open(.modules) }
                } else {
                    ActionRows(actions: actions) { open(.options($0)) }
                }
                MenuFooter(registry: registry)
            }
        }
    }

    /// Быстрые действия работающих модулей. «Не спать» не дублируем: он уже есть в карточке «Системы».
    private var actions: [QuickAction] {
        let running = registry.modules.filter { registry.status($0.descriptor.id) == .running }
        let systemCard = running.contains { $0.descriptor.id == "system" && $0.menuCard != nil }
        return running.flatMap(\.quickActions).filter { !(systemCard && $0.id == "system.awake") }
    }

    /// Карточки работающих модулей (система и т. п.).
    @ViewBuilder private var cards: some View {
        ForEach(registry.modules.filter { registry.status($0.descriptor.id) == .running }, id: \.descriptor.id) { m in
            if let card = m.menuCard { card }
        }
    }

    private var visibleModules: [any Module] { registry.modules.filter { !$0.descriptor.id.hasPrefix("test.") } }
    private var moduleCount: String {
        let on = visibleModules.filter { registry.isEnabled($0.descriptor.id) }.count
        return String(localized: "\(on) из \(visibleModules.count)")
    }

    // MARK: Страницы

    @ViewBuilder private func subpage(_ p: MenuPage) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            switch p {
            case .options(let a):
                PageHeader(title: a.title) { open(nil) }
                VStack(spacing: 2) {
                    ForEach(a.options) { o in OptionRow(action: o) }
                }
            case .modules:
                PageHeader(title: String(localized: "Модули")) { open(nil) }
                // Не выше ~10 строк: дальше прокрутка, чтобы меню не вылезало за экран.
                ScrollView {
                    Card {
                        ForEach(visibleModules, id: \.descriptor.id) { m in ModuleRow(module: m, registry: registry) }
                    }
                }
                .frame(height: min(CGFloat(visibleModules.count) * 46 + 4, 480))
            }
        }
    }
}

enum MenuPage: Equatable {
    case options(QuickAction)
    case modules

    static func == (a: MenuPage, b: MenuPage) -> Bool {
        switch (a, b) {
        case (.options(let x), .options(let y)): x.id == y.id
        case (.modules, .modules): true
        default: false
        }
    }
}

enum MenuTab: String, CaseIterable, Identifiable {
    case actions, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .actions: String(localized: "Действия")
        case .system: String(localized: "Система")
        }
    }
}

// MARK: - Шапка, предупреждения, подвал

/// Шапка: название и состояние; справа — настоящие кнопки (настройки, хоткеи, выход) с подсказками и сочетаниями.
private struct MenuHeader: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    /// «Две вкладки»: в шапке только настройки, хоткеи и выход — в подвале.
    let compactButtons: Bool

    private var appName: String { Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "My Mac Perfection" }

    var body: some View {
        let problem = launchGuard.safeMode || !registry.problems.isEmpty
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(appName).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary).lineLimit(1)
                HStack(spacing: 6) {
                    if problem { StatusDot(Palette.warning) }
                    Text(launchGuard.safeMode ? String(localized: "Безопасный режим") : registry.summary)
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            .padding(.leading, Spacing.xs)
            Spacer(minLength: Spacing.s)
            if !compactButtons {
                HeaderButton(symbol: "keyboard", title: String(localized: "Хоткеи"), keys: "⌘/") { showHotkeys(registry) }
                    .keyboardShortcut("/", modifiers: .command)
            }
            HeaderButton(symbol: "gearshape", title: String(localized: "Настройки"), keys: settingsKeys) { showSettings() }
                .keyboardShortcut(",", modifiers: .command)
            if !compactButtons {
                HeaderButton(symbol: "power", title: String(localized: "Выйти"), keys: "⌘Q") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
    }

    private var settingsKeys: String { KeyboardShortcuts.getShortcut(for: .openSettings)?.description ?? "⌘," }
}

private func showSettings() {
    FloatingPanelController.current?.close()
    SettingsWindowController.shared.show()
}

private func showHotkeys(_ registry: ModuleRegistry) {
    FloatingPanelController.current?.close()
    HotkeysSheetController.shared.toggle(registry: registry)
}

/// Кнопка-значок шапки: подложка на наведении, подсказка с сочетанием.
private struct HeaderButton: View {
    let symbol: String
    let title: String
    let keys: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(hover ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 30, height: 30)
                .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("\(title)  \(keys)")
        .accessibilityLabel(title)
    }
}

/// Подвал «Двух вкладок»: хоткеи и выход — обычные кнопки во всю ширину.
private struct MenuFooter: View {
    let registry: ModuleRegistry

    var body: some View {
        HStack(spacing: Spacing.s) {
            FooterButton(symbol: "keyboard", title: String(localized: "Хоткеи"), keys: "⌘/") { showHotkeys(registry) }
                .keyboardShortcut("/", modifiers: .command)
            FooterButton(symbol: "power", title: String(localized: "Выйти"), keys: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
    }
}

private struct FooterButton: View {
    let symbol: String
    let title: String
    let keys: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
                Text(title).font(Typo.body).foregroundStyle(Palette.textPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: Radius.button, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("\(title)  \(keys)")
    }
}

/// Предупреждения: обновление, безопасный режим, отключённый перехват, модули, выключенные после падений.
private struct MenuNotices: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    private let hub = InputHub.shared
    private let updater = AppUpdater.shared

    var body: some View {
        if let ver = updater.availableVersion {
            Notice(symbol: "arrow.down.circle.fill", tint: Palette.accent,
                   text: String(localized: "Доступна версия \(ver)"), action: String(localized: "Обновить")) {
                FloatingPanelController.current?.close()
                updater.check()
            }
        }
        if launchGuard.safeMode {
            Notice(symbol: "exclamationmark.triangle.fill", tint: Palette.warning,
                   text: launchGuard.safeModeReason ?? String(localized: "Модули не запущены"), action: String(localized: "Выйти")) {
                LaunchGuard.relaunch()
            }
        }
        if hub.state == .suspended {
            Notice(symbol: "hand.raised.fill", tint: Palette.warning,
                   text: String(localized: "Перехваты отключены"), action: String(localized: "Включить")) {
                hub.resume()
                registry.retryProblems()
            }
        }
        ForEach(Array(registry.disabledByGuard.keys.sorted()), id: \.self) { id in
            Notice(symbol: "exclamationmark.octagon.fill", tint: Palette.danger,
                   text: String(localized: "«\(registry.module(id)?.descriptor.name ?? id)» выключен после двух падений"), action: nil) {}
        }
    }
}

// MARK: - Вкладки

/// Переключатель вкладок: подложка, выбранная вкладка светлее и ездит пружиной.
private struct MenuTabs: View {
    @Binding var selection: MenuTab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MenuTab.allCases) { t in
                let on = selection == t
                Button { withAnimation(Springs.control) { selection = t } } label: {
                    Text(t.title).font(Typo.body)
                        .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fillStrong)
                                    .matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Palette.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Действия

/// «Пульт»: плитки в один ряд (до пяти), дальше — ровными рядами без хвоста из одной-двух.
private struct ActionTiles: View {
    let actions: [QuickAction]
    let openOptions: (QuickAction) -> Void

    var body: some View {
        if !actions.isEmpty {
            let n = actions.count
            let cols = n <= 5 ? n : (n == 6 || n == 9 ? 3 : 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
                ForEach(actions) { a in ActionTile(action: a, openOptions: openOptions) }
            }
        }
    }
}

private struct ActionTile: View {
    let action: QuickAction
    let openOptions: (QuickAction) -> Void
    @State private var hover = false

    var body: some View {
        Button { perform(action, openOptions) } label: {
            VStack(spacing: 4) {
                Image(systemName: action.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(action.color.color)
                    .frame(height: 22)
                Text(action.title).font(Typo.caption).foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.85)
                Text(action.hotkeyText ?? " ").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .opacity(action.hotkeyText == nil ? 0 : 1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.s + 2)
            .overlay(alignment: .topTrailing) {
                // У действия есть варианты — значок «ещё» в углу.
                if !action.options.isEmpty {
                    Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.textSecondary)
                        .padding(6)
                }
            }
            .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(action.hotkeyText.map { "\(action.title)  \($0)" } ?? action.title)
        .accessibilityLabel(action.title)
    }
}

/// «Две вкладки»: действия строками по два, нечётное последнее — во всю ширину.
private struct ActionRows: View {
    let actions: [QuickAction]
    let openOptions: (QuickAction) -> Void

    var body: some View {
        let pairs = stride(from: 0, to: actions.count, by: 2).map { Array(actions[$0..<min($0 + 2, actions.count)]) }
        VStack(spacing: 6) {
            ForEach(pairs, id: \.first!.id) { pair in
                HStack(spacing: 6) {
                    ForEach(pair) { a in ActionRow(action: a, openOptions: openOptions) }
                }
            }
        }
    }
}

private struct ActionRow: View {
    let action: QuickAction
    let openOptions: (QuickAction) -> Void
    @State private var hover = false

    var body: some View {
        Button { perform(action, openOptions) } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: action.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(action.color.color)
                    .frame(width: 22)
                Text(action.title).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Spacer(minLength: 4)
                if !action.options.isEmpty {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                } else if let k = action.hotkeyText {
                    Text(k).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(action.hotkeyText.map { "\(action.title)  \($0)" } ?? action.title)
        .accessibilityLabel(action.title)
    }
}

/// Действие с вариантами открывает их страницей; без вариантов — закрыть меню и выполнить.
private func perform(_ action: QuickAction, _ openOptions: (QuickAction) -> Void) {
    if !action.options.isEmpty { openOptions(action); return }
    FloatingPanelController.current?.close()
    action.run()
}

// MARK: - Страницы и строки

/// Шапка страницы: «назад» (и Esc) и название.
private struct PageHeader: View {
    let title: String
    let back: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hover ? Palette.textPrimary : Palette.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .onHover { hover = $0 }
            .keyboardShortcut(.cancelAction)
            .help(String(localized: "Назад  Esc"))
            .accessibilityLabel(String(localized: "Назад"))
            Text(title).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
            Spacer()
        }
    }
}

/// Вариант действия на странице: значок, название, сочетание справа; подсветка на всю ширину.
private struct OptionRow: View {
    let action: QuickAction
    @State private var hover = false

    var body: some View {
        Button {
            FloatingPanelController.current?.close()
            action.run()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: action.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(action.color.color)
                    .frame(width: 24)
                Text(action.title).font(Typo.body).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: Spacing.s)
                if let k = action.hotkeyText { KeyHint(k) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(hover ? Palette.fillStrong : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.1), value: hover)
        .accessibilityLabel(action.title)
    }
}

/// Строка-переход («Модули»): значок, название, значение и шеврон; вид как у «Занятых портов».
private struct MenuNavRow: View {
    let symbol: String
    let title: String
    let value: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Palette.textSecondary).frame(width: 24)
                Text(title).font(Typo.body).foregroundStyle(Palette.textPrimary)
                Spacer()
                if let value { Text(value).font(Typo.caption).foregroundStyle(Palette.textSecondary) }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            }
            .padding(10)
            .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Нажатие слегка сжимает кнопку — отклик в момент касания, без задержки.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ModuleRow: View {
    let module: any Module
    let registry: ModuleRegistry
    @State private var hover = false

    var body: some View {
        let d = module.descriptor
        let status = registry.status(d.id)
        let on = registry.isEnabled(d.id)
        // Подпись — только у выключенного или проблемного модуля. Щелчок по имени открывает страницу модуля.
        HStack(spacing: Spacing.s) {
            Button {
                FloatingPanelController.current?.close()
                SettingsWindowController.shared.show(.module(d.id))
            } label: {
                HStack(spacing: Spacing.s) {
                    IconTile(d.symbol, color: d.color.color, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.name).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        if let sub = on ? status.reason : String(localized: "Выключен") {
                            Text(sub).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary.opacity(hover ? 0.8 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(String(localized: "Открыть настройки модуля"))
            Toggle("", isOn: Binding(get: { registry.isEnabled(d.id) }, set: { registry.setEnabled(d.id, $0) }))
                .toggleStyle(TintedToggleStyle())
                .labelsHidden()
                .accessibilityLabel(d.name)
        }
        .padding(.horizontal, Spacing.m)
        .frame(minHeight: 44)
    }
}

struct Notice: View {
    let symbol: String
    let tint: Color
    let text: String
    let action: String?
    let perform: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(Typo.caption).foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.s)
            if let action { Button(action, action: perform).buttonStyle(.secondary) }
        }
        .padding(Spacing.s + 2)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
    }
}

#if DEBUG
extension Notification.Name {
    /// Самопроверка: открыть страницу главного меню (`menupage …`).
    static let mainMenuDebugPage = Notification.Name("mainMenu.debugPage")
}
#endif
