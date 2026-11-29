import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

/// Доработки Mac — исправления неудобств macOS. Каждое исправление — раздел со своим тумблером.
/// Модуль держит один обработчик в InputHub и раздаёт события включённым разделам по очереди.
public final class MacFixesModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "macfixes", name: String(localized: "Доработки Mac"),
        summary: String(localized: "Исправляет неудобства macOS"),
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
        if finder.isEnabled {
            // Новый файл, «открыть здесь», Delete — только когда впереди Finder.
            let front = NSWorkspace.shared.frontmostApplication
            let pid = front?.bundleIdentifier == "com.apple.finder" ? front?.processIdentifier : nil
            if finderExtras.handle(type, event, pid: pid) == .swallow { return .swallow }
            if finder.handle(type, event) == .swallow { return .swallow }
        }
        return .pass
    }
}

/// Раздел настроек: заголовок с тумблером и содержимое под ним.
struct FixSection<Content: View>: View {
    let title: String
    let summary: String
    let symbol: String
    @Binding var isOn: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let tint = ModuleColor.finder.color
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                IconTile(symbol, color: tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.panelTitle).foregroundStyle(Palette.textPrimary)
                    Text(summary).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $isOn).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                    .accessibilityLabel(title)
            }
            if isOn { content }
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
    @AppStorage(FinderMenuBridge.enabledKey) private var menuOn = true
    @AppStorage(LayoutFix.enabledKey) private var layoutOn = true
    @AppStorage(AppLayouts.enabledKey) private var appLayoutOn = true
    @AppStorage(InstantSwitch.enabledKey) private var instantOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            SecureInputBanner()
            FixSection(title: "Finder", summary: String(localized: "Вырезание файлов по ⌘X и переименование по F2"),
                       symbol: "folder", isOn: $finderOn) {
                FinderSection(fix: module.finder)
                FinderExtrasSection()
            }
            .onChange(of: finderOn) { _, on in if !on { module.finder.reset() } }
            FixSection(title: String(localized: "Правый клик в Finder"), summary: String(localized: "Новый файл, путь, вырезать, «Открыть в…», скрытые файлы, значок папки — прямо в меню Finder"),
                       symbol: "contextualmenu.and.cursorarrow", isOn: $menuOn) {
                FinderMenuSection(bridge: module.finderMenu)
            }
            .onChange(of: menuOn) { _, on in on ? module.finderMenu.start() : module.finderMenu.stop() }
            FixSection(title: String(localized: "Эмодзи по имени"), summary: String(localized: "Набери «:» и слово — :огонь, :fire — и выбери эмодзи прямо там, где печатаешь"),
                       symbol: "face.smiling", isOn: $emojiOn) {
                EmojiSection()
            }
            .onChange(of: emojiOn) { _, on in on ? module.emoji.start() : module.emoji.stop() }
            FixSection(title: String(localized: "Исправить раскладку"), summary: String(localized: "Набрал «ghbdtn» — вызови, и последнее слово станет «привет», а раскладка переключится. Выделил текст — исправится выделенное. Ещё раз — вернётся как было"),
                       symbol: "character.textbox", isOn: $layoutOn) {
                LayoutFixSection()
            }
            .onChange(of: layoutOn) { _, on in on ? module.layoutFix.start() : module.layoutFix.stop() }
            FixSection(title: String(localized: "Мгновенная смена языка"), summary: String(localized: "Нажал смену языка — сразу печатай: буквы идут на новом языке, не дожидаясь, пока macOS доиграет переключение"),
                       symbol: "bolt.horizontal", isOn: $instantOn) {
                Card {
                    Row(String(localized: "Чем меняешь язык"), subtitle: InstantSwitch.triggersTitle) {
                        IconTile("globe", color: ModuleColor.finder.color, size: 24)
                    }
                }
            }
            .onChange(of: instantOn) { _, on in on ? module.instantSwitch.start() : module.instantSwitch.stop() }
            FixSection(title: String(localized: "Раскладка для каждого приложения"), summary: String(localized: "Mac помнит, какая раскладка была в каждом приложении, и сам включает её, когда к нему возвращаешься"),
                       symbol: "keyboard.badge.ellipsis", isOn: $appLayoutOn) {
                AppLayoutsSection(layouts: module.appLayouts)
            }
            .onChange(of: appLayoutOn) { _, on in on ? module.appLayouts.start() : module.appLayouts.stop() }
            FixSection(title: String(localized: "Защита от ⌘Q и ⌘W"), summary: String(localized: "Случайное нажатие не закрывает приложение"),
                       symbol: "hand.raised", isOn: $quitOn) {
                QuitGuardSection()
            }
            .onChange(of: quitOn) { _, on in if !on { module.quitGuard.reset() } }
            FixSection(title: String(localized: "«Музыка» по клавише Play"), summary: String(localized: "Play больше не открывает «Музыку»"),
                       symbol: "music.note", isOn: $musicOn) {
                MusicBlockSection()
            }
            FixSection(title: String(localized: "Установка из DMG"), summary: String(localized: "Открыл образ — приложение в «Программах» в один клик"),
                       symbol: "externaldrive.badge.plus", isOn: $dmgOn) {
                DMGSection()
            }
        }
    }
}

/// Как вызывать исправление раскладки.
struct LayoutFixSection: View {
    @AppStorage(LayoutFix.triggerKey) private var trigger = LayoutFix.Trigger.doubleShift.rawValue

    var body: some View {
        let tint = ModuleColor.finder.color
        Card {
            Row(String(localized: "Как вызвать"), subtitle: trigger == LayoutFix.Trigger.doubleShift.rawValue
                ? String(localized: "Два быстрых нажатия ⇧ подряд, без других клавиш") : String(localized: "Сочетание ниже")) {
                IconTile("shift", color: tint, size: 24)
            } trailing: {
                Picker("", selection: $trigger) {
                    ForEach(LayoutFix.Trigger.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
            if trigger == LayoutFix.Trigger.hotkey.rawValue {
                Row(String(localized: "Сочетание")) { IconTile("command", color: tint, size: 24) } trailing: { HotkeyField(.fixLayout) }
            }
            Row(String(localized: "Раскладки"), subtitle: KeyLayout.enabled.map(\.name).joined(separator: " ↔ ")) {
                IconTile("globe", color: tint, size: 24)
            }
        }
    }
}

/// Запомненные раскладки приложений: можно сменить или забыть.
struct AppLayoutsSection: View {
    let layouts: AppLayouts

    var body: some View {
        let tint = ModuleColor.finder.color
        let all = KeyLayout.enabled
        let apps = layouts.map.keys.sorted { Self.name($0) < Self.name($1) }
        Card {
            if apps.isEmpty {
                Row(String(localized: "Пока пусто"), subtitle: String(localized: "Переключи раскладку в любом приложении — она запомнится за ним")) {
                    IconTile("keyboard", color: tint, size: 24)
                }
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
    }

    private static func url(_ bundle: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) }

    static func name(_ bundle: String) -> String {
        url(bundle).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundle
    }

    static func icon(_ bundle: String) -> Image {
        Image(nsImage: url(bundle).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(named: NSImage.applicationIconName)!)
    }
}
