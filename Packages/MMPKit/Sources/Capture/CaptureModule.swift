import AppKit
import Core
import KeyboardShortcuts
import SwiftUI
import os

extension KeyboardShortcuts.Name {
    static let captureFull = Self("capture.full", default: .init(.three, modifiers: [.command, .shift]))
    static let captureArea = Self("capture.area", default: .init(.four, modifiers: [.command, .shift]))
    static let captureText = Self("capture.text", default: .init(.two, modifiers: [.command, .shift]))
    static let captureScroll = Self("capture.scroll", default: .init(.six, modifiers: [.command, .shift]))
}

/// «Снимки»: весь экран, область (пробел — окно, щелчок — окно под курсором), текст и QR с экрана.
/// Снимок сразу в буфере; в углу миниатюра: копировать, сохранить, закрепить, править, утащить.
public final class CaptureModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "capture", name: "Снимки",
        summary: "Снимки экрана, области и окна, текст и QR с экрана, закрепление поверх окон",
        symbol: "camera.viewfinder", color: .capture, permissions: [.screenRecording])

    static let styleKey = ModuleDefaults(moduleID: "capture").key("selection")
    static let soundKey = ModuleDefaults(moduleID: "capture").key("sound")
    static var style: SelectionStyle { SelectionStyle(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .frozen }
    static var sound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }

    private var log = Logger(subsystem: "capture", category: "capture")
    private weak var hub: InputHub?
    private var session: SelectionSession?
    private var scroll: ScrollSession?
    /// Самопроверка: готовый снимок с прокруткой — в файл, а не в буфер.
    private var debugScrollPath: String?
    private let thumbs = ThumbnailCenter()
    private let pins = PinCenter()
    private let editor = EditorCenter()
    private var running = false
    private static var hotkeysRegistered = false

    public init() {}

    public var hotkeys: [HotkeyItem] {
        [HotkeyItem(.captureFull, "Снимок экрана"), HotkeyItem(.captureArea, "Снимок области или окна"),
         HotkeyItem(.captureText, "Текст и QR с экрана"), HotkeyItem(.captureScroll, "Снимок с прокруткой")]
    }

    public var quickActions: [QuickAction] {
        [QuickAction(id: "capture.area", title: "Снимок", symbol: "camera.viewfinder", color: .capture) { [weak self] in
            // Дать главному меню закрыться, чтобы оно не попало в кадр.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.captureArea() }
        }]
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        hub = context.input
        running = true
        thumbs.actions = ShotActions(
            copy: { $0.copy() },
            save: { [weak self] in self?.save($0) },
            pin: { [weak self] in self?.pins.pin($0) },
            edit: { [weak self] in self?.editor.open($0) })
        editor.onSave = { [weak self] in self?.save($0) }
        editor.onPin = { [weak self] in self?.pins.pin($0) }
        pins.onCopy = { $0.copy(); Toasts.shared.show("Снимок скопирован") }
        pins.onSave = { [weak self] in self?.save($0) }
        pins.onRecognize = { [weak self] in self?.recognize($0) }
        if !Self.hotkeysRegistered {
            Self.hotkeysRegistered = true
            KeyboardShortcuts.onKeyDown(for: .captureFull) { [weak self] in if self?.running == true { self?.captureFull() } }
            KeyboardShortcuts.onKeyDown(for: .captureArea) { [weak self] in if self?.running == true { self?.captureArea() } }
            KeyboardShortcuts.onKeyDown(for: .captureText) { [weak self] in if self?.running == true { self?.captureArea(text: true) } }
            KeyboardShortcuts.onKeyDown(for: .captureScroll) { [weak self] in if self?.running == true { self?.captureScroll() } }
        }
        return Grabber.permitted ? .running : .limited("Нужна «Запись экрана»")
    }

    public func deactivate() {
        running = false
        session?.finish(.cancel)
        session = nil
        thumbs.dismissAll()
    }

    public func settingsView() -> AnyView { AnyView(CaptureSettings()) }

    // MARK: Снимки

    private func permitted() -> Bool {
        guard Grabber.permitted else {
            CGRequestScreenCaptureAccess()
            Toasts.shared.show("Нужна «Запись экрана»", symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
            return false
        }
        return true
    }

    func captureFull() {
        guard permitted(), session == nil, let screen = NSScreen.underMouse else { return }
        Task { @MainActor in
            do {
                let img = try await Grabber.display(screen)
                deliver(Shot(image: img, rect: screen.frame, screen: screen, scale: screen.backingScaleFactor))
            } catch {
                fail(error)
            }
        }
    }

    func captureArea(text: Bool = false) {
        guard permitted(), session == nil, let hub else { return }
        let s = SelectionSession(hub: hub, textMode: text)
        session = s
        s.begin(style: Self.style) { [weak self] result in
            self?.session = nil
            self?.finish(result, text: text)
        }
    }

    /// Снимок с прокруткой: выделить область (по живому экрану — она будет меняться), затем прокручивать.
    func captureScroll(debugRect: NSRect? = nil) {
        guard permitted(), session == nil, scroll == nil, let hub else { return }
        let begin = { [weak self] (rect: NSRect, screen: NSScreen) in
            guard let self else { return }
            let s = ScrollSession(hub: hub, rect: rect, screen: screen, log: self.log)
            s.onFinish = { [weak self] img, rect, screen in
                guard let self else { return }
                self.scroll = nil
                guard let img else { return }
                if let path = self.debugScrollPath {
                    self.debugScrollPath = nil
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    self.log.notice("scroll: в файл \(img.width)×\(img.height)")
                    return
                }
                self.deliver(Shot(image: img, rect: rect, screen: screen, scale: screen.backingScaleFactor))
            }
            self.scroll = s
            s.start()
        }
        if let r = debugRect, let screen = NSScreen.screens.first(where: { $0.frame.intersects(r) }) { begin(r, screen); return }
        let sel = SelectionSession(hub: hub, textMode: false)
        session = sel
        sel.begin(style: .live) { [weak self] result in
            self?.session = nil
            switch result {
            case let .area(rect, screen, _), let .window(_, rect, screen): begin(rect, screen)
            case .cancel: break
            }
        }
    }

    private func finish(_ result: SelectionSession.Result, text: Bool) {
        Task { @MainActor in
            do {
                switch result {
                case .cancel:
                    return
                case let .area(rect, screen, frozen):
                    let img: CGImage
                    if let frozen { img = frozen } else { img = try await Grabber.region(rect, on: screen) }
                    let shot = Shot(image: img, rect: rect, screen: screen, scale: screen.backingScaleFactor)
                    text ? recognize(shot) : deliver(shot)
                case let .window(id, rect, screen):
                    let img = try await Grabber.window(id, scale: screen.backingScaleFactor)
                    deliver(Shot(image: img, rect: rect, screen: screen, scale: screen.backingScaleFactor))
                }
            } catch {
                fail(error)
            }
        }
    }

    /// Снимок готов: звук, вспышка по контуру, в буфер, миниатюра вылетает в угол.
    private func deliver(_ shot: Shot) {
        if Self.sound { NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", byReference: true)?.play() }
        Flash.show(shot.rect)
        shot.copy()
        thumbs.show(shot)
        log.info("Снимок \(shot.image.width)×\(shot.image.height)")
    }

    private func recognize(_ shot: Shot) {
        Flash.show(shot.rect)
        log.info("Распознаю \(shot.image.width)×\(shot.image.height)")
        Task { @MainActor in
            let found = await Recognizer.run(shot.image)
            log.info("Распознавание готово")
            let pb = NSPasteboard.general
            if let code = found.codes.first {
                pb.clearContents()
                pb.setString(code, forType: .string)
                let link = URL(string: code).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
                thumbs.showText(title: "QR-код скопирован", body: code, link: link, from: shot.rect, screen: shot.screen)
            } else if !found.text.isEmpty {
                pb.clearContents()
                pb.setString(found.text, forType: .string)
                let lines = found.text.split(separator: "\n").count
                thumbs.showText(title: "Текст скопирован · \(lines) \(Self.lines(lines))", body: found.text, link: nil,
                                from: shot.rect, screen: shot.screen)
            } else {
                Toasts.shared.show("Текст не найден", symbol: "text.viewfinder", tint: Palette.warning)
            }
            log.info("Распознано: строк \(found.text.split(separator: "\n").count), кодов \(found.codes.count)")
        }
    }

    static func lines(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        if d == 1 && h != 11 { return "строка" }
        if (2...4).contains(d) && !(12...14).contains(h) { return "строки" }
        return "строк"
    }

    private func save(_ shot: Shot) {
        guard let url = CaptureFiles.save(shot) else {
            Toasts.shared.show("Не удалось сохранить", symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
            return
        }
        Toasts.shared.show("Сохранено в «\(url.deletingLastPathComponent().lastPathComponent)»", symbol: "square.and.arrow.down")
    }

    private func fail(_ error: Error) {
        log.error("Снимок не удался: \(error.localizedDescription, privacy: .public)")
        Toasts.shared.show("Снимок не удался", symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
    }

    // MARK: Самопроверка

    /// full | area | text | areaat x y w h (Cocoa) | thumbfile <путь> | pinfile <путь> | cancel
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "full": captureFull()
        case "area": captureArea()
        case "text": captureArea(text: true)
        case "cancel": session?.finish(.cancel)
        case "areaat", "textat":
            guard p.count == 5, let x = Double(p[1]), let y = Double(p[2]), let w = Double(p[3]), let h = Double(p[4]) else { return }
            captureArea(text: p[0] == "textat")
            func pick(_ tries: Int) {
                guard let s = session else { return }
                if s.ready { s.debugSelect(NSRect(x: x, y: y, width: w, height: h)) } else if tries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { pick(tries - 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pick(20) }
        case "editdemo":
            // editdemo — пометки всех видов в открытом редакторе
            guard let m = editor.debugModel else { return }
            let w = m.size.width, h = m.size.height
            m.add(Annotation(kind: .arrow(CGPoint(x: w * 0.15, y: h * 0.85), CGPoint(x: w * 0.45, y: h * 0.55)), ink: .red, weight: .regular))
            m.add(Annotation(kind: .rect(CGRect(x: w * 0.62, y: h * 0.05, width: w * 0.35, height: h * 0.6)), ink: .blue, weight: .regular))
            m.add(Annotation(kind: .text(CGPoint(x: w * 0.05, y: h * 0.45), "Вот здесь"), ink: .red, weight: .regular))
            m.add(Annotation(kind: .step(CGPoint(x: w * 0.55, y: h * 0.8), 1), ink: .red, weight: .regular))
            m.add(Annotation(kind: .step(CGPoint(x: w * 0.65, y: h * 0.8), 2), ink: .green, weight: .regular))
            m.add(Annotation(kind: .blur(CGRect(x: w * 0.04, y: h * 0.06, width: w * 0.3, height: h * 0.14)), ink: .red, weight: .regular))
            m.add(Annotation(kind: .marker((0...20).map { CGPoint(x: w * 0.05 + CGFloat($0) * w * 0.02, y: h * 0.3) }), ink: .yellow, weight: .regular))
            m.selected = m.annotations[1].id
            log.notice("editor: окно \(self.editor.debugWindowNumber) пометок \(m.annotations.count)")
        case "editexport":
            // editexport <путь> — готовый снимок из редактора в файл
            guard p.count > 1, let m = editor.debugModel, let img = m.render() else { return }
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p.dropFirst().joined(separator: " ")))
            log.notice("editor: экспорт \(img.width)×\(img.height)")
        case "editcrop":
            editor.debugModel?.crop = CGRect(x: 10, y: 10, width: 300, height: 150)
        case "thumbfile", "pinfile", "textfile", "editfile":
            guard p.count > 1, let img = NSImage(contentsOfFile: p.dropFirst().joined(separator: " ")),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let s = NSScreen.main else { return }
            let shot = Shot(image: cg, rect: NSRect(x: s.frame.midX - 200, y: s.frame.midY - 120, width: 400, height: 240), screen: s, scale: 2)
            switch p[0] {
            case "pinfile": pins.pin(shot)
            case "textfile": recognize(shot)
            case "editfile": editor.open(shot)
            default: thumbs.show(shot)
            }
        case "cursor":
            let cur = NSCursor.currentSystem, x = NSCursor.crosshair
            log.notice("cursor: сейчас \(cur.map { "\($0.hotSpot) \($0.image.size)" } ?? "-", privacy: .public) прицел \("\(x.hotSpot) \(x.image.size)", privacy: .public)")
        case "pinclick":
            // pinclick — щелчок по последнему закреплённому снимку (событием в само окно) и его состояние
            pins.debugClick(log: log)
        case "thumbhover": thumbs.debugHover()
        case "scrollat":
            // scrollat x y w h — снимок с прокруткой этой области (Cocoa)
            guard p.count == 5, let x = Double(p[1]), let y = Double(p[2]), let w = Double(p[3]), let h = Double(p[4]) else { return }
            captureScroll(debugRect: NSRect(x: x, y: y, width: w, height: h))
        case "scrollauto": scroll?.debugAuto()
        case "scroll": captureScroll()
        case "hittest":
            // hittest x y (Cocoa) — чьё окно получит нажатие в этой точке
            guard p.count == 3, let x = Double(p[1]), let y = Double(p[2]) else { return }
            let n = NSWindow.windowNumber(at: NSPoint(x: x, y: y), belowWindowWithWindowNumber: 0)
            let own = NSApp.windows.contains { $0.windowNumber == n }
            log.notice("hittest: окно \(n) наше=\(own)")
        case "scrollstate": log.notice("scroll: высота \(self.scroll?.debugHeight ?? -1)")
        case "scrolldone":
            debugScrollPath = p.count > 1 ? p.dropFirst().joined(separator: " ") : nil
            scroll?.finish(cancel: false)
        case "windows":
            log.notice("cap: миниатюра \(self.thumbs.debugWindowNumber) закреп \(self.pins.debugWindowNumber)")
        case "closeall":
            thumbs.dismissAll(); pins.closeAll()
        default: break
        }
    }
}

// MARK: - Настройки

/// Системные сочетания снимков (⌘⇧3, ⌘⇧4): включены — перехватят наши. Читаем com.apple.symbolichotkeys;
/// там хранятся только изменённые, а отсутствие записи значит «включено».
enum SystemScreenshotKeys {
    static var enabled: Bool {
        let d = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        return [28, 30].contains { id in (d[String(id)] as? [String: Any])?["enabled"] as? Bool ?? true }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

struct CaptureSettings: View {
    @AppStorage(CaptureModule.styleKey) private var style = SelectionStyle.frozen.rawValue
    @AppStorage(CaptureModule.soundKey) private var sound = true
    @AppStorage(CaptureFiles.folderKey) private var folder = ""
    @State private var systemOn = SystemScreenshotKeys.enabled

    var body: some View {
        let tint = ModuleColor.capture.color
        VStack(alignment: .leading, spacing: Spacing.l) {
            if systemOn { SystemKeysGuide() }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel("Сочетания")
                Card {
                    Row("Снимок экрана") { IconTile("display", color: tint, size: 24) } trailing: { HotkeyField(.captureFull) }
                    Row("Область или окно", subtitle: "Пробел — режим окна, щелчок без протяжки — окно под курсором, esc — отмена") {
                        IconTile("viewfinder", color: tint, size: 24)
                    } trailing: { HotkeyField(.captureArea) }
                    Row("Текст и QR с экрана", subtitle: "Распознанное сразу в буфере") {
                        IconTile("text.viewfinder", color: tint, size: 24)
                    } trailing: { HotkeyField(.captureText) }
                    Row("Снимок с прокруткой", subtitle: "Выдели область и прокручивай сам или включи автопрокрутку. Return — готово, esc — отмена") {
                        IconTile("arrow.up.and.down.text.horizontal", color: tint, size: 24)
                    } trailing: { HotkeyField(.captureScroll) }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SectionLabel("Снимок")
                Card {
                    Row("Выделение", subtitle: style == SelectionStyle.frozen.rawValue
                        ? "Экран замирает: видео и меню не убегут, у курсора лупа"
                        : "Экран живой, кадр — в миг отпускания") {
                        IconTile("snowflake", color: tint, size: 24)
                    } trailing: {
                        Picker("", selection: $style) {
                            ForEach(SelectionStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                    }
                    Row("Звук затвора") { IconTile("speaker.wave.2", color: tint, size: 24) } trailing: {
                        Toggle("", isOn: $sound).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                            .accessibilityLabel("Звук затвора")
                    }
                    Row("Папка для сохранения", subtitle: CaptureFiles.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                        IconTile("folder", color: tint, size: 24)
                    } trailing: {
                        Button("Выбрать…") { choose() }.buttonStyle(.secondary)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                withAnimation { systemOn = SystemScreenshotKeys.enabled }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = CaptureFiles.folder
        panel.prompt = "Выбрать"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}

/// Пошагово: как выключить системные ⌘⇧3 и ⌘⇧4, чтобы они достались приложению.
struct SystemKeysGuide: View {
    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
            VStack(alignment: .leading, spacing: 6) {
                Text("⌘⇧3 и ⌘⇧4 сейчас забирает macOS").font(Typo.body).foregroundStyle(Palette.textPrimary)
                VStack(alignment: .leading, spacing: 3) {
                    step(1, "Открой Системные настройки → Клавиатура")
                    step(2, "Нажми «Сочетания клавиш…» и выбери «Снимки экрана»")
                    step(3, "Сними галочки у ⌘⇧3 и ⌘⇧4 — эта плашка исчезнет сама")
                }
                Button("Открыть настройки клавиатуры") { SystemScreenshotKeys.openSettings() }
                    .buttonStyle(.secondary)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.warning.opacity(0.12)))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.onAccent)
                .frame(width: 16, height: 16).background(Circle().fill(Palette.warning))
            Text(text).font(Typo.caption).foregroundStyle(Palette.textPrimary)
        }
    }
}
