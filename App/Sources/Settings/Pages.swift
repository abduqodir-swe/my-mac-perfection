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
        HStack(alignment: .top, spacing: Spacing.m) {
            ForEach(AppTheme.allCases) { theme in
                let on = raw == theme.rawValue
                Button { raw = theme.rawValue } label: {
                    VStack(spacing: 6) {
                        ThemeThumb(theme: theme)
                            .frame(width: 84, height: 56)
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
        .frame(maxWidth: .infinity)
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

    private var isDev: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true }
    private var bundleID: String { Bundle.main.bundleIdentifier ?? "?" }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle(String(localized: "Обзор"), registry.summary)
                .task {
                    // Пока страница открыта, следим за автозапуском: его могли поменять в Системных настройках.
                    while !Task.isCancelled {
                        autostart.refresh()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel(String(localized: "Оформление"))
                Card { ThemePicker() }
            }
            Card {
                Row(String(localized: "Запускать при входе в систему"),
                    subtitle: autostart.needsApproval ? String(localized: "Нужно подтвердить в Системных настройках → Объекты входа") : autostart.lastError) {
                    EmptyView()
                } trailing: {
                    if autostart.needsApproval {
                        Button("Открыть") { autostart.openLoginItemsSettings() }.buttonStyle(.secondary)
                    } else {
                        Toggle("", isOn: Binding(get: { autostart.isEnabled }, set: { autostart.set($0) }))
                            .toggleStyle(TintedToggleStyle(tint: Palette.accent)).labelsHidden()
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
                Row(String(localized: "Движение"), subtitle: String(localized: "Упругость острова и панелей")) {
                    EmptyView()
                } trailing: {
                    Picker("", selection: $motion) {
                        ForEach(MotionStyle.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                }
                Row(String(localized: "Знакомство"), subtitle: String(localized: "Остров покажет приветствие и разрешения ещё раз")) {
                    EmptyView()
                } trailing: {
                    Button("Показать") {
                        SettingsWindowController.shared.close()
                        OnboardingWindowController.shared.show()
                    }
                    .buttonStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel(String(localized: "Эта копия"))
                Card {
                    Row(isDev ? String(localized: "Dev-сборка") : String(localized: "Стабильная сборка"),
                        subtitle: String(localized: "\(bundleID) · версия \(version)")) {
                        StatusDot(isDev ? Palette.warning : Palette.success)
                    }
                    Row(String(localized: "Расположение"), subtitle: Bundle.main.bundlePath) {
                        EmptyView()
                    } trailing: {
                        Button("Показать") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                            .buttonStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Разрешения

struct PermissionsPage: View {
    let registry: ModuleRegistry
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle(String(localized: "Разрешения"), String(localized: "Проверяются на лету: если отозвать, зависящие модули перейдут в ограниченный режим"))
            PermissionsCard(registry: registry)
        }
    }
}

/// Карточка разрешений. Главная кнопка одна — у первого невыданного разрешения.
struct PermissionsCard: View {
    let registry: ModuleRegistry
    @State private var center = PermissionCenter.shared

    var body: some View {
        let firstMissing = Permission.allCases.first { !center.isGranted($0) }
        Card {
            ForEach(Permission.allCases) { p in
                PermissionRow(permission: p, registry: registry, primary: p == firstMissing)
            }
        }
    }
}

struct PermissionRow: View {
    let permission: Permission
    let registry: ModuleRegistry
    let primary: Bool
    @State private var center = PermissionCenter.shared

    var body: some View {
        let users = registry.modules.filter { $0.descriptor.permissions.contains(permission) }
        Row(permission.title, subtitle: permission.purpose) {
            EmptyView()
        } trailing: {
            HStack(spacing: Spacing.s) {
                HStack(spacing: 3) {
                    ForEach(users, id: \.descriptor.id) { StatusDot($0.descriptor.color.color).help($0.descriptor.name) }
                }
                if center.isGranted(permission) {
                    Label("Выдано", systemImage: "checkmark.circle.fill")
                        .font(Typo.caption).foregroundStyle(Palette.success)
                } else if primary {
                    Button("Выдать") { center.request(permission) }.buttonStyle(.primary)
                } else {
                    Button("Выдать") { center.request(permission) }.buttonStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Хоткеи

struct HotkeysPage: View {
    var registry: ModuleRegistry { AppDelegate.shared.registry }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle(String(localized: "Хоткеи"), String(localized: "Глобальные сочетания. Нажми на поле и введи сочетание"))
            Card {
                ForEach(Hotkeys.app) { h in
                    Row(h.title) { EmptyView() } trailing: { HotkeyField(h.name) }
                }
            }
            ForEach(registry.modules.filter { !$0.hotkeys.isEmpty }, id: \.descriptor.id) { m in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    SectionLabel(m.descriptor.name)
                    Card {
                        ForEach(m.hotkeys) { h in
                            Row(h.title) { IconTile(m.descriptor.symbol, color: m.descriptor.color.color, size: 22) } trailing: {
                                HotkeyField(h.name)
                            }
                        }
                    }
                }
            }
            Card {
                Row(String(localized: "Аварийное отключение перехватов"), subtitle: String(localized: "Зашито в приложение, не меняется")) {
                    EmptyView()
                } trailing: { KeyHint(InputHub.panicTitle) }
            }
        }
    }
}

// MARK: - Диагностика

struct DiagnosticsPage: View {
    let registry: ModuleRegistry
    let launchGuard: LaunchGuard
    @State private var hub = InputHub.shared
    @State private var log: [Diagnostics.LogLine] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle(String(localized: "Диагностика"), launchGuard.safeMode ? (launchGuard.safeModeReason ?? String(localized: "Безопасный режим")) : nil)
            modulesCard
            inputCard
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel(String(localized: "Последние ошибки и важные события, 60 минут"))
                Card {
                    if log.isEmpty {
                        Row(String(localized: "Ничего не случилось")) { StatusDot(Palette.success) }
                    } else {
                        ForEach(log.suffix(8)) { l in
                            Row(l.message, subtitle: "\(l.date.formatted(date: .omitted, time: .standard)) · \(l.category) · \(l.level)") {
                                StatusDot(l.level == String(localized: "ошибка") ? Palette.danger : Palette.warning)
                            }
                        }
                    }
                }
            }
            HStack {
                Button("Сохранить отчёт…") { saveReport() }.buttonStyle(.secondary)
                Spacer()
                if launchGuard.safeMode {
                    Button("Выйти из безопасного режима") { LaunchGuard.relaunch() }.buttonStyle(.primary)
                } else {
                    Button("Безопасный режим") { LaunchGuard.relaunchInSafeMode() }.buttonStyle(.secondary)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                log = Diagnostics.recentLog(minutes: 60, errorsOnly: true)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var modulesCard: some View {
        let enabled = registry.modules.filter { registry.isEnabled($0.descriptor.id) || registry.disabledByGuard[$0.descriptor.id] != nil }
        let running = enabled.filter { registry.status($0.descriptor.id) == .running }
        let other = enabled.filter { registry.status($0.descriptor.id) != .running }
        let runningNames = running.map(\.descriptor.name).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel(String(localized: "Модули"))
            Card {
                if !running.isEmpty {
                    // Работающие сворачиваются в одну строку.
                    Row(String(localized: "Работают: \(runningNames)")) { StatusDot(Palette.success) }
                }
                ForEach(other, id: \.descriptor.id) { m in
                    HStack(spacing: 0) {
                        IconTile(m.descriptor.symbol, color: m.descriptor.color.color, size: 22).padding(.leading, Spacing.m)
                        StatusRow(id: m.descriptor.id, status: registry.status(m.descriptor.id), registry: registry)
                    }
                }
                if enabled.isEmpty { Row(String(localized: "Все модули выключены")) { StatusDot(Palette.textSecondary) } }
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel(String(localized: "Перехват ввода"))
            Card {
                Row(hubTitle, subtitle: hub.handlerOwners.isEmpty ? String(localized: "Обработчиков нет") : String(localized: "Обработчики: \(handlerNames)")) {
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
                Row(String(localized: "Перезапусков после тайм-аута"), subtitle: hub.lastRestart.map { String(localized: "Последний: \($0.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(AppLocale.current)))") }) {
                    EmptyView()
                } trailing: { Text("\(hub.restarts)").font(Typo.numeric).foregroundStyle(Palette.textPrimary) }
                Row(String(localized: "Аварийная комбинация"), subtitle: String(localized: "Разом отключает все перехваты. Не работает в полях паролей (Secure Input)")) {
                    EmptyView()
                } trailing: { KeyHint(InputHub.panicTitle) }
            }
        }
    }

    private var handlerNames: String { hub.handlerOwners.joined(separator: ", ") }

    private var hubTitle: String {
        switch hub.state {
        case .idle: String(localized: "Не нужен: ни один модуль не перехватывает ввод")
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
        let text = Diagnostics.report(registry: registry, launchGuard: launchGuard)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            Toasts.shared.show(String(localized: "Отчёт сохранён"))
        } catch {
            Toasts.shared.show(String(localized: "Отчёт не сохранён: \(error.localizedDescription)"), symbol: "xmark.octagon.fill", tint: Palette.danger)
        }
    }
}

// MARK: - Перенос настроек

struct TransferPage: View {
    @State private var transfer = SettingsTransfer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle(String(localized: "Перенос настроек"), String(localized: "Все настройки одним файлом — для нового Mac или на всякий случай"))
            TransferCard()
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel(String(localized: "Автобэкап"))
                Card {
                    Row(String(localized: "Папка"), subtitle: transfer.backupFolder?.path ?? String(localized: "Не выбрана — автобэкап выключен")) {
                        EmptyView()
                    } trailing: {
                        Button(transfer.backupFolder == nil ? String(localized: "Выбрать…") : String(localized: "Сменить…")) { chooseFolder() }
                            .buttonStyle(.secondary)
                    }
                    if transfer.backupFolder != nil {
                        Row(String(localized: "Последний бэкап"),
                            subtitle: transfer.lastError ?? transfer.lastBackup?.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(AppLocale.current)) ?? String(localized: "Ещё не было")) {
                            StatusDot(transfer.lastError == nil ? Palette.success : Palette.danger)
                        } trailing: {
                            Button("Сохранить сейчас") { transfer.backupNow() }.buttonStyle(.secondary)
                        }
                    }
                }
                Text("Файл обновляется через несколько секунд после любого изменения настроек.")
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary).padding(.leading, Spacing.xs)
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

/// Экспорт и импорт — используется и в настройках, и на первом запуске.
struct TransferCard: View {
    var body: some View {
        Card {
            Row(String(localized: "Экспортировать настройки"), subtitle: String(localized: "Сохранить файл .json")) {
                EmptyView()
            } trailing: {
                Button("Экспорт…") { Transfer.export() }.buttonStyle(.secondary)
            }
            Row(String(localized: "Импортировать настройки"), subtitle: String(localized: "Заменит текущие значения теми, что в файле")) {
                EmptyView()
            } trailing: {
                Button("Импорт…") { Transfer.importFile() }.buttonStyle(.secondary)
            }
        }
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
