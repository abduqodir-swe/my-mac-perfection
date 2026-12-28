import AppKit
import Core
import SwiftUI
import os

extension SaverConfig {
    /// С языком интерфейса приложения: заставка рисует слова и даты на нём (свой каталог строк ей не виден).
    var withAppLanguage: SaverConfig {
        var c = self
        c.language = SaverLanguage(rawValue: AppLanguage.current.rawValue)
        return c
    }

    /// Выбор из файла — с текущим языком приложения.
    static func loadInApp() -> SaverConfig { load().withAppLanguage }

    /// Язык сменили (приложение перезапустилось) — записать его в файл, чтобы заставка заговорила на нём же.
    static func syncLanguage() {
        let c = loadInApp()
        if c != load() { c.save() }
    }
}

/// Установка заставки в систему и показ во весь экран.
enum SaverInstaller {
    static let name = "My Mac Perfection.saver"

    /// Заставка внутри приложения (собирается вместе с ним).
    static var bundled: URL? {
        let u = Bundle.main.resourceURL?.appendingPathComponent(name)
        return u.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    static var installed: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Screen Savers/\(name)")
    }

    enum State { case missing, outdated, current }

    static var state: State {
        guard FileManager.default.fileExists(atPath: installed.path) else { return .missing }
        guard let b = bundled else { return .current }
        let v1 = Bundle(url: installed)?.infoDictionary?["CFBundleVersion"] as? String
        let v2 = Bundle(url: b)?.infoDictionary?["CFBundleVersion"] as? String
        let d1 = (try? FileManager.default.attributesOfItem(atPath: installed.appendingPathComponent("Contents/MacOS").path)[.modificationDate]) as? Date
        let d2 = (try? FileManager.default.attributesOfItem(atPath: b.appendingPathComponent("Contents/MacOS").path)[.modificationDate]) as? Date
        return v1 == v2 && (d1 ?? .distantPast) >= (d2 ?? .distantPast) ? .current : .outdated
    }

    /// Скопировать заставку в ~/Library/Screen Savers; хост заставок перезапускается, чтобы взять новую версию.
    @discardableResult
    static func install() -> Bool {
        guard let b = bundled else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: installed.path) { try fm.removeItem(at: installed) }
            try fm.copyItem(at: b, to: installed)
        } catch {
            Log.logger("system").error("Заставка: не установилась — \(error.localizedDescription, privacy: .public)")
            return false
        }
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        kill.arguments = ["legacyScreenSaver"]
        kill.standardError = FileHandle.nullDevice
        kill.standardOutput = FileHandle.nullDevice
        try? kill.run()
        Log.logger("system").notice("Заставка: установлена в \(installed.path, privacy: .public)")
        return true
    }

    static func openSystemSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension") { NSWorkspace.shared.open(u) }
    }
}

/// Предпросмотр во весь экран: своё окно поверх всего; щелчок, клавиша или движение мыши — закрыть.
final class SaverPreviewWindow {
    nonisolated deinit {}
    static let shared = SaverPreviewWindow()
    private var windows: [NSWindow] = []
    private var monitors: [Any] = []
    private var opened = Date.distantPast

    var windowNumbers: [Int] { windows.map(\.windowNumber) }

    func show(_ config: SaverConfig, screens: [NSScreen] = NSScreen.screens) {
        close()
        opened = Date()
        for s in screens {
            let w = NSWindow(contentRect: s.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = NSHostingView(rootView: SaverStage(config: config.withAppLanguage))
            w.setFrame(s.frame, display: true)
            w.orderFrontRegardless()
            windows.append(w)
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved]
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] e in
            self?.maybeClose(e); return nil
        } as Any)
        if let g = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.maybeClose(e) }
        }) { monitors.append(g) }
    }

    /// Самопроверка: стиль в окне 960 × 540 в углу экрана (не закрывает весь экран).
    func showSmall(_ config: SaverConfig) {
        close()
        guard let s = NSScreen.main else { return }
        let r = NSRect(x: s.visibleFrame.minX + 20, y: s.visibleFrame.minY + 20, width: 960, height: 540)
        let w = NSWindow(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SaverStage(config: config.withAppLanguage, still: true))
        w.orderFrontRegardless()
        windows.append(w)
    }

    private func maybeClose(_ e: NSEvent) {
        // Первые полсекунды мышь ещё «доезжает» после щелчка по кнопке.
        guard Date().timeIntervalSince(opened) > 0.6 else { return }
        if e.type == .mouseMoved, abs(e.deltaX) + abs(e.deltaY) < 4 { return }
        close()
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        // Содержимое снимаем: спрятанное окно со SwiftUI иначе продолжает рисовать заставку.
        windows.forEach { $0.contentView = nil; $0.orderOut(nil) }
        windows = []
    }
}

/// «Система» → «Заставка»: живое превью, стиль, время и цвет, установка в систему.
struct SaverSettings: View {
    @State private var config = SaverConfig.loadInApp()
    @State private var state = SaverInstaller.state
    @Environment(\.themeStyle) private var style

    var body: some View {
        Group {
            SettingsSection(String(localized: "Заставка")) {
                preview
                    .onChange(of: config) { _, c in c.save() }
                    .onAppear { state = SaverInstaller.state }
                installRow
            }
            SettingsSection(String(localized: "Время и цвет")) {
                Row(String(localized: "24-часовой формат")) { EmptyView() } trailing: {
                    Toggle("", isOn: $config.hour24).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                Row(String(localized: "Секунды")) { EmptyView() } trailing: {
                    Toggle("", isOn: $config.seconds).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                if !config.style.isClock {
                    Row(String(localized: "Часы поверх"), subtitle: String(localized: "В правом нижнем углу")) { EmptyView() } trailing: {
                        Toggle("", isOn: $config.overlayClock).toggleStyle(TintedToggleStyle()).labelsHidden()
                    }
                }
                Row(String(localized: "Дата")) { EmptyView() } trailing: {
                    Toggle("", isOn: $config.date).toggleStyle(TintedToggleStyle()).labelsHidden()
                }
                Row(String(localized: "Цвет")) { EmptyView() } trailing: {
                    Picker("", selection: $config.accent) {
                        ForEach(SaverAccent.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
        }
    }

    /// Живое превью и выбор стиля одной строкой секции.
    private var preview: some View {
        VStack(spacing: Spacing.m) {
            SaverStage(config: config, still: true)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.panelBorder, lineWidth: 1))
                .frame(maxWidth: 520)
            // Выбранный стиль — акцентом: свой в наших темах, системный в «Базовой» и «Системной».
            let accent = style.systemControls ? Color.accentColor : Palette.accent
            let onAccent = style.systemControls ? Color.white : Palette.onAccent
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach(SaverStyle.allCases) { s in
                    let on = config.style == s
                    Button { config.style = s } label: {
                        Text(s.title).font(.system(size: 12, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? onAccent : Palette.textPrimary)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? accent : Palette.fillStrong))
                    }
                    .buttonStyle(.plain)
                    .help(s.about)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Text(config.style.about).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .padding(style == .native ? EdgeInsets(top: Spacing.s, leading: 0, bottom: Spacing.s, trailing: 0)
                                  : EdgeInsets(top: Spacing.m, leading: Spacing.m, bottom: Spacing.m, trailing: Spacing.m))
        .frame(maxWidth: .infinity)
    }

    private var installRow: some View {
        Row(state == .current ? String(localized: "Заставка установлена") : state == .outdated ? String(localized: "Есть новая версия заставки") : String(localized: "Заставка не установлена"),
            subtitle: state == .current ? String(localized: "Выбери её в Системных настройках") : nil) {
            StatusDot(state == .current ? Palette.success : Palette.warning)
        } trailing: {
            HStack(spacing: Spacing.s) {
                if state != .current {
                    Button(state == .missing ? String(localized: "Установить") : String(localized: "Обновить")) {
                        if SaverInstaller.install() { state = SaverInstaller.state; SaverInstaller.openSystemSettings() }
                    }
                    .buttonStyle(.primary)
                } else {
                    Button("Настройки заставки") { SaverInstaller.openSystemSettings() }.buttonStyle(.secondary)
                }
                Button("Во весь экран") { SaverPreviewWindow.shared.show(config) }.buttonStyle(.secondary)
            }
        }
    }
}
