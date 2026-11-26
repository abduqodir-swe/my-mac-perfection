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

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle("Обзор", registry.summary)
                .task {
                    // Пока страница открыта, следим за автозапуском: его могли поменять в Системных настройках.
                    while !Task.isCancelled {
                        autostart.refresh()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel("Оформление")
                Card { ThemePicker() }
            }
            Card {
                Row("Запускать при входе в систему",
                    subtitle: autostart.needsApproval ? "Нужно подтвердить в Системных настройках → Объекты входа" : autostart.lastError) {
                    EmptyView()
                } trailing: {
                    if autostart.needsApproval {
                        Button("Открыть") { autostart.openLoginItemsSettings() }.buttonStyle(.secondary)
                    } else {
                        Toggle("", isOn: Binding(get: { autostart.isEnabled }, set: { autostart.set($0) }))
                            .toggleStyle(TintedToggleStyle(tint: Palette.accent)).labelsHidden()
                    }
                }
                Row("Движение", subtitle: "Упругость острова и панелей") {
                    EmptyView()
                } trailing: {
                    Picker("", selection: $motion) {
                        ForEach(MotionStyle.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                }
                Row("Знакомство", subtitle: "Остров покажет приветствие и разрешения ещё раз") {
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
                SectionLabel("Эта копия")
                Card {
                    Row(isDev ? "Dev-сборка" : "Стабильная сборка",
                        subtitle: "\(Bundle.main.bundleIdentifier ?? "?") · версия \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")") {
                        StatusDot(isDev ? Palette.warning : Palette.success)
                    }
                    Row("Расположение", subtitle: Bundle.main.bundlePath) {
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
            PageTitle("Разрешения", "Проверяются на лету: если отозвать, зависящие модули перейдут в ограниченный режим")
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
            PageTitle("Хоткеи", "Глобальные сочетания. Нажми на поле и введи сочетание")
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
                Row("Аварийное отключение перехватов", subtitle: "Зашито в приложение, не меняется") {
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
            PageTitle("Диагностика", launchGuard.safeMode ? (launchGuard.safeModeReason ?? "Безопасный режим") : nil)
            modulesCard
            inputCard
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel("Последние ошибки и важные события, 60 минут")
                Card {
                    if log.isEmpty {
                        Row("Ничего не случилось") { StatusDot(Palette.success) }
                    } else {
                        ForEach(log.suffix(8)) { l in
                            Row(l.message, subtitle: "\(l.date.formatted(date: .omitted, time: .standard)) · \(l.category) · \(l.level)") {
                                StatusDot(l.level == "ошибка" ? Palette.danger : Palette.warning)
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
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Модули")
            Card {
                if !running.isEmpty {
                    // Работающие сворачиваются в одну строку.
                    Row("Работают: \(running.map(\.descriptor.name).joined(separator: ", "))") { StatusDot(Palette.success) }
                }
                ForEach(other, id: \.descriptor.id) { m in
                    HStack(spacing: 0) {
                        IconTile(m.descriptor.symbol, color: m.descriptor.color.color, size: 22).padding(.leading, Spacing.m)
                        StatusRow(id: m.descriptor.id, status: registry.status(m.descriptor.id), registry: registry)
                    }
                }
                if enabled.isEmpty { Row("Все модули выключены") { StatusDot(Palette.textSecondary) } }
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Перехват ввода")
            Card {
                Row(hubTitle, subtitle: hub.handlerOwners.isEmpty ? "Обработчиков нет" : "Обработчики: \(hub.handlerOwners.joined(separator: ", "))") {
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
                Row("Перезапусков после тайм-аута", subtitle: hub.lastRestart.map { "Последний: \($0.formatted(date: .abbreviated, time: .standard))" }) {
                    EmptyView()
                } trailing: { Text("\(hub.restarts)").font(Typo.numeric).foregroundStyle(Palette.textPrimary) }
                Row("Аварийная комбинация", subtitle: "Разом отключает все перехваты. Не работает в полях паролей (Secure Input)") {
                    EmptyView()
                } trailing: { KeyHint(InputHub.panicTitle) }
            }
        }
    }

    private var hubTitle: String {
        switch hub.state {
        case .idle: "Не нужен: ни один модуль не перехватывает ввод"
        case .running: "Работает"
        case .suspended: "Отключён аварийной комбинацией"
        case .noPermission: "Нет «Универсального доступа»"
        case .failed: "Система не дала создать перехватчик"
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
        panel.nameFieldStringValue = "Отчёт \(Date().formatted(.iso8601.year().month().day())).txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = Diagnostics.report(registry: registry, launchGuard: launchGuard)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            Toasts.shared.show("Отчёт сохранён")
        } catch {
            Toasts.shared.show("Отчёт не сохранён: \(error.localizedDescription)", symbol: "xmark.octagon.fill", tint: Palette.danger)
        }
    }
}

// MARK: - Перенос настроек

struct TransferPage: View {
    @State private var transfer = SettingsTransfer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            PageTitle("Перенос настроек", "Все настройки одним файлом — для нового Mac или на всякий случай")
            TransferCard()
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel("Автобэкап")
                Card {
                    Row("Папка", subtitle: transfer.backupFolder?.path ?? "Не выбрана — автобэкап выключен") {
                        EmptyView()
                    } trailing: {
                        Button(transfer.backupFolder == nil ? "Выбрать…" : "Сменить…") { chooseFolder() }
                            .buttonStyle(.secondary)
                    }
                    if transfer.backupFolder != nil {
                        Row("Последний бэкап",
                            subtitle: transfer.lastError ?? transfer.lastBackup?.formatted(date: .abbreviated, time: .standard) ?? "Ещё не было") {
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
        panel.prompt = "Выбрать"
        if panel.runModal() == .OK, let url = panel.url { transfer.backupFolder = url }
    }
}

/// Экспорт и импорт — используется и в настройках, и на первом запуске.
struct TransferCard: View {
    var body: some View {
        Card {
            Row("Экспортировать настройки", subtitle: "Сохранить файл .json") {
                EmptyView()
            } trailing: {
                Button("Экспорт…") { Transfer.export() }.buttonStyle(.secondary)
            }
            Row("Импортировать настройки", subtitle: "Заменит текущие значения теми, что в файле") {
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
            Toasts.shared.show("Настройки экспортированы")
        } catch {
            Toasts.shared.show("Не экспортировано: \(error.localizedDescription)", symbol: "xmark.octagon.fill", tint: Palette.danger)
        }
    }

    static func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Импортировать"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let n = try SettingsTransfer.shared.importSettings(from: url)
            AppDelegate.shared.reloadModules()
            Toasts.shared.show("Импортировано настроек: \(n)")
        } catch {
            let alert = NSAlert()
            alert.messageText = "Настройки не импортированы"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
