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

    func close() { window.close() }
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

    var body: some View {
        HStack(spacing: 0) {
            switch style {
            case .island:
                sidebar.frame(width: 200).background(Palette.sidebar)
                Rectangle().fill(Palette.panelBorder).frame(width: 1)
            case .basic:
                sidebar.frame(width: 210).background(BehindWindowMaterial(.sidebar).ignoresSafeArea())
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            case .glass:
                // Боковая панель — отдельная стеклянная плашка над размытыми обоями.
                sidebar.frame(width: 200)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(8)
            }
            ScrollView {
                content
                    .padding(.horizontal, Spacing.xxl)
                    .padding(.top, 44)
                    .padding(.bottom, Spacing.xxl)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 780, minHeight: 520)
        .background {
            // Стекло на всё окно: окно прозрачное, сквозь него преломляются обои и окна позади.
            if style == .glass { Color.clear.glassEffect(.clear, in: Rectangle()).ignoresSafeArea() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 40)
            SectionLabel(String(localized: "Основное")).padding(.horizontal, Spacing.s).padding(.bottom, 2)
            item(.overview, String(localized: "Обзор"), "square.grid.2x2", Palette.accent)
            item(.permissions, String(localized: "Разрешения"), "lock.shield", Palette.accent)
            item(.hotkeys, String(localized: "Хоткеи"), "command", Palette.accent)
            item(.diagnostics, String(localized: "Диагностика"), "stethoscope", Palette.accent)
            item(.transfer, String(localized: "Перенос настроек"), "arrow.left.arrow.right", Palette.accent)
            SectionLabel(String(localized: "Модули")).padding(.horizontal, Spacing.s).padding(.top, Spacing.m).padding(.bottom, 2)
            ForEach(registry.modules, id: \.descriptor.id) { m in
                item(.module(m.descriptor.id), m.descriptor.name, m.descriptor.symbol, m.descriptor.color.color,
                     dot: registry.isEnabled(m.descriptor.id) ? registry.status(m.descriptor.id).dotColor : nil)
            }
            Spacer()
        }
        .padding(.horizontal, Spacing.s)
    }

    private func item(_ page: SettingsPage, _ title: String, _ symbol: String, _ color: Color, dot: Color? = nil) -> some View {
        let selected = nav.page == page
        let basic = style == .basic
        return Button { nav.page = page } label: {
            HStack(spacing: Spacing.s) {
                IconTile(symbol, color: color, size: basic ? 20 : 22)
                Text(title).font(basic ? .system(size: 13) : Typo.body)
                    .foregroundStyle(basic ? (selected ? Color.white : Color.primary) : Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let dot { StatusDot(dot) }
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
            if let m = registry.module(id) { ModulePage(module: m, registry: registry) }
        }
    }
}

/// Заголовок страницы настроек.
struct PageTitle: View {
    let title: String
    let subtitle: String?
    init(_ title: String, _ subtitle: String? = nil) { self.title = title; self.subtitle = subtitle }
    @Environment(\.themeStyle) private var style
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(style == .basic ? .system(size: 17, weight: .bold) : Typo.windowTitle)
                .foregroundStyle(Palette.textPrimary)
            if let subtitle { Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary) }
        }
        .padding(.bottom, Spacing.s)
    }
}

// MARK: - Модуль

struct ModulePage: View {
    let module: any Module
    let registry: ModuleRegistry
    @Environment(\.themeStyle) private var style

    var body: some View {
        let d = module.descriptor
        let status = registry.status(d.id)
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.m) {
                IconTile(d.symbol, color: d.color.color, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(style == .basic ? .system(size: 17, weight: .bold) : Typo.windowTitle)
                        .foregroundStyle(style == .basic ? Palette.textPrimary : d.color.color)
                    Text(d.summary).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { registry.isEnabled(d.id) }, set: { registry.setEnabled(d.id, $0) }))
                    .toggleStyle(TintedToggleStyle(tint: d.color.color)).labelsHidden()
            }
            if registry.isEnabled(d.id) || registry.disabledByGuard[d.id] != nil {
                Card { StatusRow(id: d.id, status: status, registry: registry) }
            }
            if !d.permissions.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    SectionLabel(String(localized: "Разрешения"))
                    Card {
                        ForEach(d.permissions) { p in PermissionRow(permission: p, registry: registry, primary: false) }
                    }
                }
            }
            module.settingsView()
        }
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
