import Core
import KeyboardShortcuts
import SwiftUI

/// Главное меню: пульт, а не список настроек. Шапка, предупреждения, модули, подвал.
struct MainMenuView: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    private let hub = InputHub.shared
    private let updater = AppUpdater.shared
    /// Список модулей свёрнут — меню короче (сводка и так в шапке).
    @AppStorage("mainMenu.modulesOpen") private var modulesOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            header
            notices
            quickActions
            cards
            modules
            footer
        }
        .padding(Spacing.m)
        .frame(width: 340)
    }

    private var appName: String { Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "My Mac Perfection" }

    /// Шапка: имя и строка состояния. Точка появляется, только когда что-то не так.
    private var header: some View {
        let problem = launchGuard.safeMode || !registry.problems.isEmpty
        return VStack(alignment: .leading, spacing: 2) {
            Text(appName).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
            HStack(spacing: 6) {
                if problem { StatusDot(Palette.warning) }
                Text(launchGuard.safeMode ? String(localized: "Безопасный режим") : registry.summary)
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.horizontal, Spacing.xs)
        .padding(.top, 2)
    }

    @ViewBuilder private var notices: some View {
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

    /// Плитки быстрых действий работающих модулей, по четыре в ряд.
    @ViewBuilder private var quickActions: some View {
        let actions = registry.modules
            .filter { registry.status($0.descriptor.id) == .running }
            .flatMap(\.quickActions)
        if !actions.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 4), spacing: Spacing.s) {
                ForEach(actions) { a in QuickTile(action: a) }
            }
        }
    }

    /// Карточки работающих модулей (мониторинг и т. п.).
    @ViewBuilder private var cards: some View {
        ForEach(registry.modules.filter { registry.status($0.descriptor.id) == .running }, id: \.descriptor.id) { m in
            if let card = m.menuCard { card }
        }
    }

    private var modules: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Button {
                withAnimation(Springs.panel) { modulesOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    SectionLabel(String(localized: "Модули"))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.textSecondary)
                        .rotationEffect(.degrees(modulesOpen ? 90 : 0))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if modulesOpen {
                // Не выше ~6 строк: дальше прокрутка, чтобы меню не вылезало за экран.
                ScrollView {
                    Card {
                        ForEach(registry.modules.filter { !$0.descriptor.id.hasPrefix("test.") }, id: \.descriptor.id) { m in
                            ModuleRow(module: m, registry: registry)
                        }
                    }
                }
                .frame(height: min(CGFloat(registry.modules.filter { !$0.descriptor.id.hasPrefix("test.") }.count) * 46 + 4, 330))
                .transition(.opacity)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Настройки…") {
                FloatingPanelController.current?.close()
                SettingsWindowController.shared.show()
            }
            .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            .keyboardShortcut(",", modifiers: .command)
            if let s = KeyboardShortcuts.getShortcut(for: .openSettings) { KeyHint(s.description) }
            Spacer()
            Button {
                FloatingPanelController.current?.close()
                HotkeysSheetController.shared.toggle(registry: registry)
            } label: {
                Image(systemName: "keyboard").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Шпаргалка хоткеев (⌘/)")
            .keyboardShortcut("/", modifiers: .command)
            .padding(.trailing, Spacing.s)
            Button("Выйти") { NSApp.terminate(nil) }
                .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, Spacing.xs)
    }
}

struct QuickTile: View {
    let action: QuickAction
    @State private var hover = false

    var body: some View {
        Button {
            FloatingPanelController.current?.close()
            action.run()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: action.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(action.color.color)
                    .frame(height: 22)
                Text(action.title).font(Typo.caption).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.s + 4)
            .background(hover ? Palette.fillStrong : Palette.fill, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityLabel(action.title)
    }
}

/// Нажатие слегка сжимает плитку — отклик в момент касания, без задержки.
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
