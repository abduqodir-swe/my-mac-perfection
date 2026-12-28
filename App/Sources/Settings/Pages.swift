import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Обзор

/// Выбор оформления: миниатюры окна, как в «Оформлении» macOS.
struct ThemePicker: View {
    @AppStorage(AppTheme.key) private var raw = AppTheme.island.rawValue

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.m, alignment: .top), count: 3),
                  spacing: Spacing.m) {
            ForEach(AppTheme.allCases) { theme in
                let on = raw == theme.rawValue
                Button { raw = theme.rawValue } label: {
                    VStack(spacing: 6) {
                        ThemeThumb(theme: theme)
                            .frame(width: 76, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(theme.title).font(.system(size: 11, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Оформление «\(theme.title)»")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, Spacing.m)
        .animation(.easeOut(duration: 0.15), value: raw)
    }
}

/// Миниатюра окна в данной теме: боковая панель, выделенный пункт и две карточки.
private struct ThemeThumb: View {
    let theme: AppTheme

    var body: some View {
        switch theme {
        case .island: mini(dark: true, basic: false)
        case .light: mini(dark: false, basic: false)
        case .basic: mini(dark: false, basic: true)
        case .system:
            // Настоящее окно macOS: полоса панели инструментов над содержимым.
            VStack(spacing: 0) {
                Color(hex: 0xE9E9EB).frame(height: 9)
                    .overlay(alignment: .bottom) { Color.black.opacity(0.08).frame(height: 0.5) }
                mini(dark: false, basic: true)
            }
        case .auto:
            ZStack {
                mini(dark: false, basic: false)
                mini(dark: true, basic: false).mask(
                    GeometryReader { g in
                        Path { p in
                            p.move(to: CGPoint(x: g.size.width * 0.62, y: 0))
                            p.addLine(to: CGPoint(x: g.size.width, y: 0))
                            p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                            p.addLine(to: CGPoint(x: g.size.width * 0.38, y: g.size.height))
                        }
                    })
            }
        case .glass:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x5B8CFF), Color(hex: 0xB06BFF), Color(hex: 0xFF8A65)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.32)).frame(width: 22)
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.4)).frame(height: 14)
                        RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.3))
                    }
                }
                .padding(4)
            }
        }
    }

    private func mini(dark: Bool, basic: Bool) -> some View {
        let bg = dark ? Color(hex: 0x17171A) : (basic ? Color(hex: 0xF2F2F2) : Color(hex: 0xEEEEF1))
        let side = dark ? Color.black.opacity(0.3) : (basic ? Color(hex: 0xE4E4E6) : Color.black.opacity(0.04))
        let card = dark ? Color.white.opacity(0.09) : (basic ? Color.black.opacity(0.06) : Color.white)
        let pick = basic ? Color(hex: 0x2F7BF6) : Color(hex: 0xFFB020)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) { ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(Color(hex: UInt32($0))).frame(width: 3.5) } }
                    .padding(.bottom, 2)
                RoundedRectangle(cornerRadius: 2.5).fill(basic ? pick : (dark ? Color.white.opacity(0.16) : Color.black.opacity(0.09)))
                    .frame(height: 6)
                    .overlay(alignment: .leading) { if !basic { Circle().fill(pick).frame(width: 3).padding(.leading, 2) } }
                ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 2).fill((dark ? Color.white : Color.black).opacity(0.12)).frame(width: 14, height: 3) }
                Spacer(minLength: 0)
            }
            .padding(4)
            .frame(width: 26, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(side)
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 3).fill(card).frame(height: 15)
                RoundedRectangle(cornerRadius: 3).fill(card)
            }
            .padding(5)
        }
        .background(bg)
    }
}

struct OverviewPage: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    @State private var autostart = Autostart.shared
    @AppStorage("app.motion") private var motion = MotionStyle.lively.rawValue
    @AppStorage(MainMenuLayout.key) private var menuLayout = MainMenuLayout.console.rawValue
    @AppStorage(PanelStyle.key) private var panelStyle = PanelStyle.island.rawValue
    @AppStorage(PanelTone.key) private var panelTone = PanelTone.auto.rawValue

    var body: some View {
        SettingsForm(String(localized: "Обзор"), subtitle: registry.summary) {
            SettingsSection(String(localized: "Оформление")) { ThemePicker() }
            SettingsSection(String(localized: "Всплывающие окна")) {
                Row(String(localized: "Стиль")) { EmptyView() } trailing: {
                    Picker("", selection: $panelStyle) {
                        ForEach(PanelStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if panelStyle == PanelStyle.system.rawValue {
                    Row(String(localized: "Цвет")) { EmptyView() } trailing: {
                        Picker("", selection: $panelTone) {
                            ForEach(PanelTone.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
            }
            SettingsSection(String(localized: "Главное меню")) {
                Row(String(localized: "Вид")) { EmptyView() } trailing: {
                    Picker("", selection: $menuLayout) {
                        ForEach(MainMenuLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            SettingsSection {
                Row(String(localized: "Открывать при входе в систему"),
                    subtitle: autostart.needsApproval ? String(localized: "Подтверди в Системных настройках → Объекты входа") : autostart.lastError) {
                    EmptyView()
                } trailing: {
                    if autostart.needsApproval {
                        Button("Открыть") { autostart.openLoginItemsSettings() }.buttonStyle(.secondary)
                    } else {
                        Toggle("", isOn: Binding(get: { autostart.isEnabled }, set: { autostart.set($0) }))
                            .toggleStyle(TintedToggleStyle()).labelsHidden()
                    }
                }
                Row(String(localized: "Язык"), subtitle: String(localized: "Приложение перезапустится")) {
                    EmptyView()
                } trailing: {
                    Picker("", selection: Binding(get: { AppLanguage.selected }, set: { AppLanguage.select($0) })) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row(String(localized: "Анимации")) {
                    EmptyView()
                } trailing: {
                    Picker("", selection: $motion) {
                        ForEach(MotionStyle.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Row(String(localized: "Знакомство")) {
                    EmptyView()
                } trailing: {
                    Button("Показать снова") {
                        SettingsWindowController.shared.close()
                        OnboardingWindowController.shared.show()
                    }
                    .buttonStyle(.secondary)
                }
            }
            UpdatesSection()
        }
        .task {
            // Пока страница открыта, следим за автозапуском: его могли поменять в Системных настройках.
            while !Task.isCancelled {
                autostart.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Обновления по воздуху: проверка раз в день и кнопка «Проверить».
private struct UpdatesSection: View {
    @State private var updater = AppUpdater.shared
    @State private var automatic = AppUpdater.shared.automatic
    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        SettingsSection(String(localized: "Обновления")) {
            Row(String(localized: "Версия \(version)"),
                subtitle: updater.isAvailable ? nil : String(localized: "В dev-сборке обновления выключены")) {
                EmptyView()
            } trailing: {
                if updater.isAvailable {
                    Button("Проверить") { updater.check() }
                        .buttonStyle(.secondary)
                        .disabled(!updater.canCheck)
                }
            }
            if updater.isAvailable {
                Row(String(localized: "Проверять автоматически")) {
                    EmptyView()
                } trailing: {
                    Toggle("", isOn: Binding(get: { automatic }, set: { automatic = $0; updater.automatic = $0 }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                }
            }
        }
    }
}

// MARK: - Разрешения

struct PermissionsPage: View {
    let registry: ModuleRegistry
    @State private var center = PermissionCenter.shared

    var body: some View {
        let firstMissing = Permission.allCases.first { !center.isGranted($0) }
        SettingsForm(String(localized: "Разрешения")) {
            SettingsSection {
                ForEach(Permission.allCases) { p in
                    PermissionRow(permission: p, primary: p == firstMissing)
                }
            }
        }
    }
}

struct PermissionRow: View {
    let permission: Permission
    let primary: Bool
    @State private var center = PermissionCenter.shared

    var body: some View {
        Row(permission.title, subtitle: permission.purpose) {
            EmptyView()
        } trailing: {
            if center.isGranted(permission) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.success)
                    .accessibilityLabel(String(localized: "Выдано"))
            } else if primary {
                Button("Выдать") { center.request(permission) }.buttonStyle(.primary)
            } else {
                Button("Выдать") { center.request(permission) }.buttonStyle(.secondary)
            }
        }
    }
}

// MARK: - Хоткеи

struct HotkeysPage: View {
    var registry: ModuleRegistry { AppDelegate.shared.registry }

    var body: some View {
        SettingsForm(String(localized: "Хоткеи")) {
            SettingsSection {
                ForEach(Hotkeys.app) { h in
                    Row(h.title) { EmptyView() } trailing: { HotkeyField(h.name) }
                }
            }
            ForEach(registry.modules.filter { !$0.hotkeys.isEmpty && !$0.descriptor.id.hasPrefix("test.") }, id: \.descriptor.id) { m in
                SettingsSection(m.descriptor.name) {
                    ForEach(m.hotkeys) { h in
                        Row(h.title) { EmptyView() } trailing: { HotkeyField(h.name) }
                    }
                }
            }
            SettingsSection(footer: String(localized: "Не меняется и не работает в полях паролей.")) {
                Row(String(localized: "Отключить все перехваты")) { EmptyView() } trailing: { KeyHint(InputHub.panicTitle) }
            }
        }
    }
}

// MARK: - Диагностика

struct DiagnosticsPage: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    @State private var hub = InputHub.shared
    @State private var reports = CrashReports.shared
    @State private var log: [Diagnostics.LogLine] = []

    private var isDev: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true }
    private var bundleID: String { Bundle.main.bundleIdentifier ?? "?" }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    var body: some View {
        SettingsForm(String(localized: "Диагностика"),
                     subtitle: launchGuard.safeMode ? (launchGuard.safeModeReason ?? String(localized: "Безопасный режим")) : nil) {
            modulesSection
            inputSection
            SettingsSection(String(localized: "Помочь улучшить приложение")) {
                Row(String(localized: "Отправлять отчёты о падениях"), subtitle: CrashPrompt.promise, info: CrashPrompt.details) {
                    EmptyView()
                } trailing: {
                    Picker("", selection: $reports.consent) {
                        ForEach(CrashConsent.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
            SettingsSection(String(localized: "События за час")) {
                if log.isEmpty {
                    Row(String(localized: "Ошибок не было")) { EmptyView() }
                } else {
                    ForEach(log.suffix(8)) { l in
                        Row(l.message, subtitle: "\(l.date.formatted(date: .omitted, time: .standard)) · \(l.category)") {
                            StatusDot(l.level == String(localized: "ошибка") ? Palette.danger : Palette.warning)
                        }
                    }
                }
            }
            SettingsSection(String(localized: "О приложении")) {
                Row(isDev ? String(localized: "Dev-сборка \(version)") : String(localized: "Версия \(version)"), subtitle: bundleID) {
                    EmptyView()
                } trailing: {
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        .buttonStyle(.secondary)
                }
                Row(String(localized: "Отчёт для разработчика")) {
                    EmptyView()
                } trailing: {
                    Button("Сохранить…") { saveReport() }.buttonStyle(.secondary)
                }
                Row(String(localized: "Безопасный режим"), subtitle: launchGuard.safeMode ? nil : String(localized: "Запуск без модулей")) {
                    EmptyView()
                } trailing: {
                    if launchGuard.safeMode {
                        Button("Выйти") { LaunchGuard.relaunch() }.buttonStyle(.primary)
                    } else {
                        Button("Перезапустить") { LaunchGuard.relaunchInSafeMode() }.buttonStyle(.secondary)
                    }
                }
                Row(String(localized: "Удалить приложение"), subtitle: String(localized: "Убрать автозапуск, хуки, заставку и данные в Корзину")) {
                    EmptyView()
                } trailing: {
                    Button("Удалить…") { SelfUninstall.prompt() }.buttonStyle(.secondary)
                }
            }
        }
        .task {
            // Журнал читается вне главного потока; обновляем раз в 10 с и только если он изменился.
            while !Task.isCancelled {
                let fresh = await Task.detached(priority: .utility) {
                    Diagnostics.recentLog(minutes: 60, errorsOnly: true).filter { $0.category != "Debug" }
                }.value
                if Task.isCancelled { break }
                if fresh.map({ "\($0.date.timeIntervalSince1970)\($0.message)" }) != log.map({ "\($0.date.timeIntervalSince1970)\($0.message)" }) {
                    log = fresh
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var modulesSection: some View {
        let enabled = registry.modules.filter { registry.isEnabled($0.descriptor.id) || registry.disabledByGuard[$0.descriptor.id] != nil }
        let running = enabled.filter { registry.status($0.descriptor.id) == .running }
        let other = enabled.filter { registry.status($0.descriptor.id) != .running }
        let runningNames = running.map(\.descriptor.name).joined(separator: ", ")
        return SettingsSection(String(localized: "Модули")) {
            if !running.isEmpty {
                // Работающие сворачиваются в одну строку.
                Row(String(localized: "Работают: \(runningNames)")) { StatusDot(Palette.success) }
            }
            ForEach(other, id: \.descriptor.id) { m in
                StatusRow(id: m.descriptor.id, status: registry.status(m.descriptor.id), registry: registry)
            }
            if enabled.isEmpty { Row(String(localized: "Все модули выключены")) { StatusDot(Palette.textSecondary) } }
        }
    }

    private var inputSection: some View {
        SettingsSection(String(localized: "Перехват ввода")) {
            Row(hubTitle, subtitle: hub.handlerOwners.isEmpty ? nil : handlerNames) {
                StatusDot(hubColor)
            } trailing: {
                if hub.state == .suspended {
                    Button("Включить") {
                        hub.resume()
                        registry.retryProblems()
                    }.buttonStyle(.primary)
                } else if hub.state == .noPermission {
                    Button("Выдать разрешение") { PermissionCenter.shared.request(.accessibility) }.buttonStyle(.primary)
                }
            }
            if hub.restarts > 0 {
                Row(String(localized: "Перезапуски после тайм-аута"), subtitle: hub.lastRestart.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(AppLocale.current)) }) {
                    EmptyView()
                } trailing: { Text("\(hub.restarts)").font(Typo.numeric).foregroundStyle(Palette.textPrimary) }
            }
        }
    }

    private var handlerNames: String { hub.handlerOwners.joined(separator: ", ") }

    private var hubTitle: String {
        switch hub.state {
        case .idle: String(localized: "Не используется")
        case .running: String(localized: "Работает")
        case .suspended: String(localized: "Отключён аварийной комбинацией")
        case .noPermission: String(localized: "Нет «Универсального доступа»")
        case .failed: String(localized: "Система не дала создать перехватчик")
        }
    }

    private var hubColor: Color {
        switch hub.state {
        case .running: Palette.success
        case .idle: Palette.textSecondary
        case .suspended, .noPermission: Palette.warning
        case .failed: Palette.danger
        }
    }

    private func saveReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "Отчёт \(Date().formatted(.iso8601.year().month().day())).txt")
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Журнал и краш-логи читаются вне главного потока, остальной отчёт собирается на нём.
        Task {
            let (lines, crashes) = await Task.detached(priority: .userInitiated) {
                (Diagnostics.recentLog(minutes: 60, errorsOnly: false), Diagnostics.recentCrashes())
            }.value
            let text = Diagnostics.report(registry: registry, launchGuard: launchGuard, log: lines, crashes: crashes)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                Toasts.shared.show(String(localized: "Отчёт сохранён"))
            } catch {
                Toasts.shared.show(String(localized: "Отчёт не сохранён: \(error.localizedDescription)"), symbol: "xmark.octagon.fill", tint: Palette.danger)
            }
        }
    }
}

// MARK: - Перенос настроек

struct TransferPage: View {
    @State private var transfer = SettingsTransfer.shared

    var body: some View {
        SettingsForm(String(localized: "Перенос настроек")) {
            SettingsSection(footer: String(localized: "Импорт заменяет текущие настройки.")) {
                Row(String(localized: "Файл настроек")) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        Button("Импорт…") { Transfer.importFile() }.buttonStyle(.secondary)
                        Button("Экспорт…") { Transfer.export() }.buttonStyle(.secondary)
                    }
                }
            }
            SettingsSection(String(localized: "Автобэкап"), footer: String(localized: "Файл обновляется сам после каждого изменения.")) {
                Row(String(localized: "Папка"), subtitle: transfer.backupFolder?.path ?? String(localized: "Не выбрана")) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        if transfer.backupFolder != nil {
                            Button("Выключить") { transfer.backupFolder = nil }.buttonStyle(.secondary)
                        }
                        Button(transfer.backupFolder == nil ? String(localized: "Выбрать…") : String(localized: "Сменить…")) { chooseFolder() }
                            .buttonStyle(.secondary)
                    }
                }
                if transfer.backupFolder != nil {
                    Row(String(localized: "Последний бэкап"),
                        subtitle: transfer.lastError ?? transfer.lastBackup?.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(AppLocale.current)) ?? String(localized: "Ещё не было")) {
                        EmptyView()
                    } trailing: {
                        Button("Сохранить сейчас") { transfer.backupNow() }.buttonStyle(.secondary)
                    }
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Выбрать")
        if panel.runModal() == .OK, let url = panel.url { transfer.backupFolder = url }
    }
}

enum Transfer {
    static func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = SettingsTransfer.shared.backupFileName
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsTransfer.shared.export(to: url)
            Toasts.shared.show(String(localized: "Настройки экспортированы"))
        } catch {
            Toasts.shared.show(String(localized: "Не экспортировано: \(error.localizedDescription)"), symbol: "xmark.octagon.fill", tint: Palette.danger)
        }
    }

    static func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = String(localized: "Импортировать")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let n = try SettingsTransfer.shared.importSettings(from: url)
            AppDelegate.shared.reloadModules()
            Toasts.shared.show(String(localized: "Импортировано настроек: \(n)"))
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Настройки не импортированы")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
