import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

/// Доработки Mac — исправления неудобств macOS. Каждое исправление — раздел со своим тумблером.
/// Модуль держит один обработчик в InputHub и раздаёт события включённым разделам по очереди.
public final class MacFixesModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "macfixes", name: String(localized: "Доработки Mac"),
        summary: String(localized: "Finder, раскладка, эмодзи, ⌘Q и DMG"),
        symbol: "wrench.and.screwdriver", color: .finder, permissions: [.accessibility])

    let finder = FinderFix()
    let finderExtras = FinderExtras()
    let emoji = EmojiPicker()
    let finderMenu = FinderMenuBridge()
    let quitGuard = QuitGuard()
    let musicBlock = MusicBlock()
    public let dmg = DMGInstaller()
    let layoutFix = LayoutFix()
    let appLayouts = AppLayouts()
    let instantSwitch = InstantSwitch()
    private static var hotkeysRegistered = false
    private var token: InputHandlerToken?
    private var hub: InputHub?

    public init() {}

    public var hotkeys: [HotkeyItem] { [HotkeyItem(.fixLayout, String(localized: "Исправить раскладку"))] }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        hub = context.input
        // Метка «Вырезано», оставшаяся с прошлого запуска (приложение закрылось, пока файлы ждали вставки).
        CutTag.cleanLeftovers()
        finder.configure(defaults: context.defaults, log: context.log)
        finderExtras.configure(defaults: context.defaults, log: context.log)
        emoji.configure(defaults: context.defaults, log: context.log)
        if emoji.isEnabled { emoji.start() }
        finderMenu.configure(log: context.log)
        if finderMenu.isEnabled { finderMenu.start() }
        quitGuard.configure(defaults: context.defaults, log: context.log)
        musicBlock.configure(defaults: context.defaults, log: context.log)
        musicBlock.start()
        dmg.configure(defaults: context.defaults, log: context.log)
        dmg.start()
        layoutFix.configure(log: context.log)
        if layoutFix.isEnabled { layoutFix.start() }
        appLayouts.configure(log: context.log)
        if appLayouts.isEnabled { appLayouts.start() }
        instantSwitch.configure(log: context.log)
        if instantSwitch.isEnabled { instantSwitch.start() }
        if !Self.hotkeysRegistered {
            Self.hotkeysRegistered = true
            KeyboardShortcuts.onKeyDown(for: .fixLayout) { [weak self] in self?.layoutFix.carbonHotkey() }
        }
        Hotkeys.enable(hotkeys.map(\.name))
        // Тип 14 — NX_SYSDEFINED: медиа-клавиши. flagsChanged — двойной ⇧ для раскладки.
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, CGEventType(rawValue: 14)!]
        token = context.input.register(owner: descriptor.id, priority: 100, events: events) { [unowned self] type, event in
            self.handle(type, event)
        }
        switch context.input.state {
        case .running: return .running
        case .suspended: return .limited(String(localized: "Перехват отключён аварийной комбинацией"))
        case .noPermission: return .limited(String(localized: "Перехватчик ждёт «Универсального доступа»"))
        default: return .limited(String(localized: "Перехватчик не создан"))
        }
    }

    public func deactivate() {
        finder.reset()
        finderExtras.reset()
        emoji.stop()
        finderMenu.stop()
        quitGuard.reset()
        musicBlock.stop()
        dmg.stop()
        layoutFix.stop()
        appLayouts.stop()
        instantSwitch.stop()
        Hotkeys.disable(hotkeys.map(\.name))
        if let token { hub?.unregister(token) }
        token = nil
    }

    /// Самопроверка: newfile <тип> <папка> — создать файл, как из меню ⌥⌘N, без Finder.
    public func debugNewFile(_ arg: String) {
        let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
        guard p.count == 2, let t = NewFileType(rawValue: p[0]) else { return }
        let url = FinderExtras.uniqueURL(in: URL(fileURLWithPath: p[1]), type: t)
        try? t.content.write(to: url, atomically: true, encoding: .utf8)
        Log.logger("macfixes").notice("newfile: \(url.lastPathComponent, privacy: .public) есть=\(FileManager.default.fileExists(atPath: url.path)) апплеты=\(OpenHereApp.installed.map(\.name).joined(separator: ", "), privacy: .public)")
    }

    /// Самопроверка: menufile <id> <папка> — создать файл из меню «Новый файл» без Finder.
    public func debugMenuFile(_ arg: String) {
        let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
        guard p.count == 2, let t = MenuFileType.all.first(where: { $0.id == p[0] }) else { return }
        let url = FinderMenuBridge.free(URL(fileURLWithPath: p[1]).appendingPathComponent(t.fileName))
        do { try t.make(url); Log.logger("macfixes").notice("menufile: \(url.lastPathComponent, privacy: .public) ok") }
        catch { Log.logger("macfixes").notice("menufile: ошибка \(error.localizedDescription, privacy: .public)") }
    }

    /// Самопроверка: то же, что двойной ⇧.
    public func debugFixLayout() { layoutFix.fix() }
    /// Самопроверка: столько быстрых нажатий ⇧, сколько сказано, через настоящий путь событий.
    public func debugShifts(_ n: Int) { layoutFix.debugShifts(n) }
    public func debugKeys(_ codes: [UInt16]) { layoutFix.debugKeys(codes) }
    public func debugPretendSecure(_ on: Bool) { LayoutFix.pretendSecure = on }
    public func debugProbeField() { Log.logger("macfixes").notice("поле: \(LayoutFix.probe(), privacy: .public)") }

    /// Самопроверка: layout <текст> — во что превратится выделенный текст (без ввода в приложения).
    public func debugLayout(_ text: String) {
        let all = KeyLayout.enabled
        let log = Log.logger("macfixes")
        guard let cur = KeyLayout.current, let (out, to) = LayoutFix.convert(text, all: all, current: cur) else {
            log.notice("layout: раскладок \(all.count) — переводить не во что"); return
        }
        log.notice("layout: [\(all.map(\.name).joined(separator: ", "), privacy: .public)] сейчас \(cur.name, privacy: .public): «\(text, privacy: .public)» → «\(out, privacy: .public)» (\(to.name, privacy: .public)); приложений запомнено \(self.appLayouts.map.count); смена языка: \(InstantSwitch.triggersTitle, privacy: .public)")
    }

    public func debugQuitHUD() { quitGuard.debugHUD() }
    public func debugQuitPress() { quitGuard.debugPress() }

    /// Самопроверка: emoji <запрос> — что найдётся.
    public func debugEmoji(_ q: String) {
        let r = EmojiIndex.search(q, recent: [])
        Log.logger("macfixes").notice("emoji \(q, privacy: .public): всего \(EmojiIndex.all.count) → \(r.map { "\($0.emoji):\($0.code)" }.joined(separator: " "), privacy: .public)")
    }

    public func settingsView() -> AnyView { AnyView(MacFixesSettings(module: self)) }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if type.rawValue == 14 { return musicBlock.isEnabled ? musicBlock.handle(type, event) : .pass }
        if type == .flagsChanged {
            if instantSwitch.isEnabled { _ = instantSwitch.handle(type, event) }
            return layoutFix.isEnabled ? layoutFix.handle(type, event) : .pass
        }
        // Мгновенная смена языка — первой: подменённая буква дальше идёт уже как новое нажатие.
        if instantSwitch.isEnabled, instantSwitch.handle(type, event) == .swallow { return .swallow }
        // Эмодзи по имени — первым: пока открыта сетка, Return и стрелки её.
        if emoji.isEnabled, emoji.handle(type, event) == .swallow { return .swallow }
        if layoutFix.isEnabled, layoutFix.handle(type, event) == .swallow { return .swallow }
        if quitGuard.isEnabled, quitGuard.handle(type, event) == .swallow { return .swallow }
        // Свои нажатия (стирание и печать раскладки, эмодзи, смены языка) фиксы Finder не трогают:
        // иначе стирающий ⌫ станет ⌘⌫ и унесёт выделенный файл в Корзину.
        let mark = event.getIntegerValueField(.eventSourceUserData)
        let ours = mark == LayoutFix.tag || mark == EmojiPicker.tag || mark == InstantSwitch.tag
        if finder.isEnabled, !ours {
            // Новый файл, «открыть здесь», Delete — только когда впереди Finder.
            let front = NSWorkspace.shared.frontmostApplication
            let pid = front?.bundleIdentifier == "com.apple.finder" ? front?.processIdentifier : nil
            if finderExtras.handle(type, event, pid: pid) == .swallow { return .swallow }
            if finder.handle(type, event) == .swallow { return .swallow }
        }
        return .pass
    }
}

/// Первая строка раздела: тумблер самого исправления. Подробности — в ⓘ, а не подписью.
struct FixToggleRow: View {
    let title: String
    let accessibility: String
    let info: String?
    @Binding var isOn: Bool

    init(_ title: String = String(localized: "Включено"), accessibility: String, info: String? = nil, isOn: Binding<Bool>) {
        self.title = title; self.accessibility = accessibility; self.info = info; _isOn = isOn
    }

    var body: some View {
        Row(title) { EmptyView() } trailing: {
            HStack(spacing: Spacing.s) {
                if let info { InfoButton(info) }
                Toggle("", isOn: $isOn).toggleStyle(TintedToggleStyle()).labelsHidden()
                    .accessibilityLabel(accessibility)
            }
        }
    }
}

struct MacFixesSettings: View {
    let module: MacFixesModule
    @AppStorage(FinderFix.enabledKey) private var finderOn = true
    @AppStorage(QuitGuard.enabledKey) private var quitOn = true
    @AppStorage(MusicBlock.enabledKey) private var musicOn = true
    @AppStorage(DMGInstaller.enabledKey) private var dmgOn = true
    @AppStorage(EmojiPicker.enabledKey) private var emojiOn = true
    @AppStorage(LayoutFix.enabledKey) private var layoutOn = false
    @AppStorage(AppLayouts.enabledKey) private var appLayoutOn = false
    @AppStorage(InstantSwitch.enabledKey) private var instantOn = false

    var body: some View {
        Group {
            SecureInputBanner()
            SettingsSection("Finder") {
                FixToggleRow(accessibility: "Finder", isOn: $finderOn)
                    .onChange(of: finderOn) { _, on in if !on { module.finder.reset() } }
                if finderOn {
                    FinderSection(fix: module.finder)
                    FinderExtrasSection()
                }
            }
            FinderMenuSection(bridge: module.finderMenu)
            SettingsSection(String(localized: "Эмодзи по имени")) {
                FixToggleRow(accessibility: String(localized: "Эмодзи по имени"),
                             info: String(localized: "Набери «:» и пару букв: :огонь, :fire. Return или Tab вставляет, Esc закрывает."), isOn: $emojiOn)
                    .onChange(of: emojiOn) { _, on in on ? module.emoji.start() : module.emoji.stop() }
                if emojiOn { EmojiSection() }
            }
            SettingsSection(String(localized: "Исправить раскладку")) {
                FixToggleRow(accessibility: String(localized: "Исправить раскладку"),
                             info: String(localized: "Исправляет последнее слово или выделенный текст и переключает раскладку. Повторный вызов возвращает как было."), isOn: $layoutOn)
                    .onChange(of: layoutOn) { _, on in on ? module.layoutFix.start() : module.layoutFix.stop() }
                if layoutOn { LayoutFixSection() }
            }
            SettingsSection(String(localized: "Мгновенная смена языка")) {
                FixToggleRow(accessibility: String(localized: "Мгновенная смена языка"),
                             info: String(localized: "Буквы сразу идут на новом языке, не дожидаясь, пока macOS переключится."), isOn: $instantOn)
                    .onChange(of: instantOn) { _, on in on ? module.instantSwitch.start() : module.instantSwitch.stop() }
                if instantOn {
                    Row(String(localized: "Клавиша смены языка")) { EmptyView() } trailing: {
                        Text(InstantSwitch.triggersTitle).foregroundStyle(.secondary)
                    }
                }
            }
            SettingsSection(String(localized: "Раскладка для каждого приложения")) {
                FixToggleRow(accessibility: String(localized: "Раскладка для каждого приложения"), isOn: $appLayoutOn)
                    .onChange(of: appLayoutOn) { _, on in on ? module.appLayouts.start() : module.appLayouts.stop() }
                if appLayoutOn { AppLayoutsSection(layouts: module.appLayouts) }
            }
            SettingsSection(String(localized: "Защита от ⌘Q и ⌘W")) {
                FixToggleRow(accessibility: String(localized: "Защита от ⌘Q и ⌘W"), isOn: $quitOn)
                    .onChange(of: quitOn) { _, on in if !on { module.quitGuard.reset() } }
                if quitOn { QuitGuardSection() }
            }
            SettingsSection(String(localized: "Клавиша Play")) {
                FixToggleRow(String(localized: "Не открывать «Музыку»"), accessibility: String(localized: "Не открывать «Музыку»"),
                             info: String(localized: "Если открыть «Музыку» самому, она работает как обычно."), isOn: $musicOn)
            }
            SettingsSection(String(localized: "Установка из DMG")) {
                FixToggleRow(accessibility: String(localized: "Установка из DMG"),
                             info: String(localized: "Открой .dmg, и приложение встанет в «Программы» в один клик. Перед установкой проверяются подпись и Gatekeeper."), isOn: $dmgOn)
                if dmgOn { DMGSection() }
            }
        }
    }
}

/// Как вызывать исправление раскладки.
struct LayoutFixSection: View {
    @AppStorage(LayoutFix.triggerKey) private var trigger = LayoutFix.Trigger.doubleShift.rawValue
    @AppStorage(LayoutFix.tripleKey) private var triple = true

    var body: some View {
        Row(String(localized: "Как вызвать")) { EmptyView() } trailing: {
            Picker("", selection: $trigger) {
                ForEach(LayoutFix.Trigger.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
        }
        if trigger == LayoutFix.Trigger.hotkey.rawValue {
            Row(String(localized: "Сочетание")) { EmptyView() } trailing: { HotkeyField(.fixLayout) }
        }
        FixToggleRow(String(localized: "Трижды ⇧ — вся строка"), accessibility: String(localized: "Трижды ⇧ — вся строка"),
                     info: String(localized: "Исправляет всё, что набрано с начала строки. Если перед этим был щелчок мышью или стрелки — с этого места."), isOn: $triple)
        Row(String(localized: "Раскладки")) { EmptyView() } trailing: {
            Text(KeyLayout.enabled.map(\.name).joined(separator: " ↔ ")).foregroundStyle(.secondary)
        }
    }
}

/// Запомненные раскладки приложений: можно сменить или забыть.
struct AppLayoutsSection: View {
    let layouts: AppLayouts

    var body: some View {
        let all = KeyLayout.enabled
        let apps = layouts.map.keys.sorted { Self.name($0) < Self.name($1) }
        if apps.isEmpty {
            Row(String(localized: "Пока пусто"), subtitle: String(localized: "Переключи раскладку в любом приложении"))
        }
        ForEach(apps, id: \.self) { bundle in
            Row(Self.name(bundle)) {
                Self.icon(bundle).resizable().frame(width: 24, height: 24)
            } trailing: {
                HStack(spacing: Spacing.s) {
                    Picker("", selection: Binding(get: { layouts.map[bundle] ?? "" },
                                                  set: { layouts.set(bundle, layout: $0) })) {
                        ForEach(all, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    Button {
                        layouts.set(bundle, layout: nil)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.secondary)
                    .help("Забыть")
                }
            }
        }
    }

    private static func url(_ bundle: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) }

    static func name(_ bundle: String) -> String {
        url(bundle).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundle
    }

    static func icon(_ bundle: String) -> Image {
        Image(nsImage: url(bundle).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(named: NSImage.applicationIconName)!)
    }
}
