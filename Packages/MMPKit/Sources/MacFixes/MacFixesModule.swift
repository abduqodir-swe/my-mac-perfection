import AppKit
import Core
import SwiftUI
import os

/// Mac Fixes — исправления неудобств macOS. Каждое исправление — раздел со своим тумблером.
/// Модуль держит один обработчик в InputHub и раздаёт события включённым разделам по очереди.
public final class MacFixesModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "macfixes", name: "Mac Fixes",
        summary: "Исправляет неудобства macOS",
        symbol: "wrench.and.screwdriver", color: .finder, permissions: [.accessibility])

    let finder = FinderFix()
    let finderExtras = FinderExtras()
    let emoji = EmojiPicker()
    let quitGuard = QuitGuard()
    let musicBlock = MusicBlock()
    public let dmg = DMGInstaller()
    private var token: InputHandlerToken?
    private var hub: InputHub?

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        hub = context.input
        finder.configure(defaults: context.defaults, log: context.log)
        finderExtras.configure(defaults: context.defaults, log: context.log)
        emoji.configure(defaults: context.defaults, log: context.log)
        if emoji.isEnabled { emoji.start() }
        quitGuard.configure(defaults: context.defaults, log: context.log)
        musicBlock.configure(defaults: context.defaults, log: context.log)
        musicBlock.start()
        dmg.configure(defaults: context.defaults, log: context.log)
        dmg.start()
        // Тип 14 — NX_SYSDEFINED: медиа-клавиши.
        let events: [CGEventType] = [.keyDown, .keyUp, CGEventType(rawValue: 14)!]
        token = context.input.register(owner: descriptor.id, priority: 100, events: events) { [unowned self] type, event in
            self.handle(type, event)
        }
        switch context.input.state {
        case .running: return .running
        case .suspended: return .limited("Перехват отключён аварийной комбинацией")
        case .noPermission: return .limited("Перехватчик ждёт «Универсального доступа»")
        default: return .limited("Перехватчик не создан")
        }
    }

    public func deactivate() {
        finder.reset()
        finderExtras.reset()
        emoji.stop()
        quitGuard.reset()
        musicBlock.stop()
        dmg.stop()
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

    /// Самопроверка: emoji <запрос> — что найдётся.
    public func debugEmoji(_ q: String) {
        let r = EmojiIndex.search(q, recent: [])
        Log.logger("macfixes").notice("emoji \(q, privacy: .public): всего \(EmojiIndex.all.count) → \(r.map { "\($0.emoji):\($0.code)" }.joined(separator: " "), privacy: .public)")
    }

    public func settingsView() -> AnyView { AnyView(MacFixesSettings(module: self)) }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if type.rawValue == 14 { return musicBlock.isEnabled ? musicBlock.handle(type, event) : .pass }
        // Эмодзи по имени — первым: пока открыта сетка, Return и стрелки её.
        if emoji.isEnabled, emoji.handle(type, event) == .swallow { return .swallow }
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

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            SecureInputBanner()
            FixSection(title: "Finder", summary: "Вырезание файлов по ⌘X и переименование по F2",
                       symbol: "folder", isOn: $finderOn) {
                FinderSection(fix: module.finder)
                FinderExtrasSection()
            }
            .onChange(of: finderOn) { _, on in if !on { module.finder.reset() } }
            FixSection(title: "Эмодзи по имени", summary: "Набери «:» и слово — :огонь, :fire — и выбери эмодзи прямо там, где печатаешь",
                       symbol: "face.smiling", isOn: $emojiOn) {
                EmojiSection()
            }
            .onChange(of: emojiOn) { _, on in on ? module.emoji.start() : module.emoji.stop() }
            FixSection(title: "Защита от ⌘Q и ⌘W", summary: "Случайное нажатие не закрывает приложение",
                       symbol: "hand.raised", isOn: $quitOn) {
                QuitGuardSection()
            }
            .onChange(of: quitOn) { _, on in if !on { module.quitGuard.reset() } }
            FixSection(title: "«Музыка» по клавише Play", summary: "Play больше не открывает «Музыку»",
                       symbol: "music.note", isOn: $musicOn) {
                MusicBlockSection()
            }
            FixSection(title: "Установка из DMG", summary: "Открыл образ — приложение в «Программах» в один клик",
                       symbol: "externaldrive.badge.plus", isOn: $dmgOn) {
                DMGSection()
            }
        }
    }
}
