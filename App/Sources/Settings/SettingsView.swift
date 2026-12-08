import AppKit
import Core
import SwiftUI

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    let nav = SettingsNavigation()
    private lazy var window = AppWindow(title: String(localized: "Настройки"), size: NSSize(width: 780, height: 520)) { [nav] in
        AnyView(SettingsView(registry: AppDelegate.shared.registry, launchGuard: AppDelegate.shared.launchGuard, nav: nav))
    }

    func show(_ page: SettingsPage? = nil) {
        if let page { nav.page = page }
        window.show()
    }

    var isVisible: Bool { window.isVisible }
    func close() { window.close() }
    #if DEBUG
    func debugResize(height: CGFloat) { window.debugResize(height: height) }
    #endif
}

enum SettingsPage: Hashable {
    case overview, permissions, hotkeys, diagnostics, transfer
    case module(String)
}

@Observable final class SettingsNavigation {
    var page: SettingsPage = .overview
}

struct SettingsView: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    @Bindable var nav: SettingsNavigation
    @Environment(\.themeStyle) private var style

    /// Модули в боковой панели: тестовые живут только в диагностике.
    private var modules: [any Module] { registry.modules.filter { !$0.descriptor.id.hasPrefix("test.") } }

    var body: some View {
        if style == .native { native } else { own }
    }

    // MARK: Системный вид

    private var native: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(nav.page) }, set: { if let p = $0 { nav.page = p } })) {
                Section {
                    nativeItem(.overview, String(localized: "Обзор"), "gearshape", .gray)
                    nativeItem(.permissions, String(localized: "Разрешения"), "hand.raised.fill", .blue)
                    nativeItem(.hotkeys, String(localized: "Хоткеи"), "command", .gray)
                    nativeItem(.transfer, String(localized: "Перенос настроек"), "arrow.left.arrow.right", .gray)
                    nativeItem(.diagnostics, String(localized: "Диагностика"), "stethoscope", .gray)
                }
                Section(String(localized: "Модули")) {
                    ForEach(modules, id: \.descriptor.id) { m in
                        nativeItem(.module(m.descriptor.id), m.descriptor.name, m.descriptor.symbol, m.descriptor.color.color,
                                   problem: problem(m.descriptor.id))
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(220)
        } detail: {
            content
        }
        .frame(minWidth: 780, minHeight: 520)
    }

    private func nativeItem(_ page: SettingsPage, _ title: String, _ symbol: String, _ color: Color,
                            problem: Color? = nil) -> some View {
        Label {
            HStack {
                Text(title)
                if let problem { Spacer(); StatusDot(problem) }
            }
        } icon: {
            IconTile(symbol, color: color, size: 20)
        }
        .tag(page)
    }

    // MARK: Свои темы

    private var own: some View {
        HStack(spacing: 0) {
            switch style {
            case .basic:
                sidebar.frame(width: 220).background(BehindWindowMaterial(.sidebar).ignoresSafeArea())
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            case .glass:
                // Боковая панель — отдельная стеклянная плашка над размытыми обоями.
                sidebar.frame(width: 220)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(8)
            default:
                sidebar.frame(width: 220).background(Palette.sidebar)
                Rectangle().fill(Palette.panelBorder).frame(width: 1)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, minHeight: 520)
        .background {
            // Стекло на всё окно: окно прозрачное, сквозь него преломляются обои и окна позади.
            if style == .glass { Color.clear.liquidGlass(.clear, in: Rectangle()).ignoresSafeArea() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 44)
            item(.overview, String(localized: "Обзор"), "square.grid.2x2")
            item(.permissions, String(localized: "Разрешения"), "lock.shield")
            item(.hotkeys, String(localized: "Хоткеи"), "command")
            item(.transfer, String(localized: "Перенос настроек"), "arrow.left.arrow.right")
            item(.diagnostics, String(localized: "Диагностика"), "stethoscope")
            SectionLabel(String(localized: "Модули")).padding(.horizontal, Spacing.s).padding(.top, Spacing.l).padding(.bottom, 4)
            ForEach(modules, id: \.descriptor.id) { m in
                item(.module(m.descriptor.id), m.descriptor.name, m.descriptor.symbol, m.descriptor.color.color,
                     dimmed: !registry.isEnabled(m.descriptor.id), problem: problem(m.descriptor.id))
            }
            Spacer()
        }
        .padding(.horizontal, Spacing.s)
    }

    /// Точка у модуля — только когда что-то не так: включён, но не работает в полную силу.
    private func problem(_ id: String) -> Color? {
        guard registry.isEnabled(id) || registry.disabledByGuard[id] != nil else { return nil }
        if registry.disabledByGuard[id] != nil { return Palette.danger }
        let st = registry.status(id)
        return st == .running || st == .starting ? nil : st.dotColor
    }

    private func item(_ page: SettingsPage, _ title: String, _ symbol: String, _ color: Color? = nil,
                      dimmed: Bool = false, problem: Color? = nil) -> some View {
        let selected = nav.page == page
        let basic = style == .basic
        return Button { nav.page = page } label: {
            HStack(spacing: Spacing.s) {
                if let color {
                    IconTile(symbol, color: color, size: basic ? 20 : 22)
                } else {
                    // Общие страницы — простой значок, без цветной плитки.
                    Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(basic ? Color.secondary : Palette.textSecondary)
                        .frame(width: basic ? 20 : 22)
                }
                Text(title).font(basic ? .system(size: 13) : Typo.body)
                    .foregroundStyle(basic ? (selected ? Color.white : Color.primary) : Palette.textPrimary)
                    .opacity(dimmed && !selected ? 0.5 : 1)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let problem { StatusDot(problem) }
            }
            .padding(.horizontal, Spacing.s)
            .frame(height: basic ? 28 : 30)
            .background {
                // В «Базовой» выделение — синее, как в Системных настройках.
                if selected {
                    RoundedRectangle(cornerRadius: basic ? 8 : Radius.tile, style: .continuous)
                        .fill(basic ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Palette.fillStrong))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var content: some View {
        switch nav.page {
        case .overview: OverviewPage(registry: registry, launchGuard: launchGuard)
        case .permissions: PermissionsPage(registry: registry)
        case .hotkeys: HotkeysPage()
        case .diagnostics: DiagnosticsPage(registry: registry, launchGuard: launchGuard)
        case .transfer: TransferPage()
        case .module(let id):
            if let m = registry.module(id) { ModulePage(module: m, registry: registry).id(id) }
        }
    }
}

// MARK: - Модуль

struct ModulePage: View {
    let module: any Module
    let registry: ModuleRegistry
    @Environment(\.themeStyle) private var style

    var body: some View {
        let d = module.descriptor
        SettingsForm(d.name) {
            HStack(spacing: Spacing.m) {
                IconTile(d.symbol, color: d.color.color, size: style == .native ? 36 : 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(style == .native ? .title3.weight(.semibold) : Typo.windowTitle)
                        .foregroundStyle(style == .native ? Color.primary : Palette.textPrimary)
                    Text(d.summary).font(style == .native ? .callout : Typo.caption)
                        .foregroundStyle(style == .native ? Color.secondary : Palette.textSecondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { registry.isEnabled(d.id) }, set: { registry.setEnabled(d.id, $0) }))
                    .toggleStyle(TintedToggleStyle()).labelsHidden()
                    .accessibilityLabel(d.name)
            }
        } content: {
            if needsAttention(d.id) {
                SettingsSection { StatusRow(id: d.id, status: registry.status(d.id), registry: registry) }
            }
            module.settingsView()
        }
    }

    /// Состояние показываем, только когда что-то не так. «Работает» не требует отдельной карточки.
    private func needsAttention(_ id: String) -> Bool {
        if registry.disabledByGuard[id] != nil { return true }
        guard registry.isEnabled(id) else { return false }
        let st = registry.status(id)
        return st != .running && st != .starting
    }
}

/// Строка состояния модуля: точка и слово; у проблемы — причина и кнопка.
struct StatusRow: View {
    let id: String
    let status: ModuleStatus
    let registry: ModuleRegistry

    var body: some View {
        if let guardReason = registry.disabledByGuard[id] {
            Row(guardReason, subtitle: String(localized: "Включи модуль снова, когда исправишь причину")) {
                StatusDot(Palette.danger)
            }
        } else {
            Row(status.title, subtitle: status.reason) {
                StatusDot(status.dotColor)
            } trailing: {
                switch status.fix {
                case .grant(let p):
                    Button("Выдать разрешение") { PermissionCenter.shared.request(p) }.buttonStyle(.primary)
                case .retry:
                    Button("Проверить снова") { registry.retry(id) }.buttonStyle(.secondary)
                case nil:
                    EmptyView()
                }
            }
        }
    }
}
