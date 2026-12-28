import AppKit
import Core
import KeyboardShortcuts
import ScreenCaptureKit
import SwiftUI
import os

extension KeyboardShortcuts.Name {
    static let captureFull = Self("capture.full", default: .init(.three, modifiers: [.command, .shift]))
    static let captureArea = Self("capture.area", default: .init(.four, modifiers: [.command, .shift]))
    static let captureText = Self("capture.text", default: .init(.two, modifiers: [.command, .shift]))
    static let captureScroll = Self("capture.scroll", default: .init(.six, modifiers: [.command, .shift]))
    static let captureRuler = Self("capture.ruler", default: .init(.seven, modifiers: [.command, .shift]))
}

/// «Снимки»: весь экран, область (пробел — окно, щелчок — окно под курсором), текст и QR с экрана.
/// Снимок сразу в буфере; в углу миниатюра: копировать, сохранить, закрепить, править, утащить.
public final class CaptureModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "capture", name: String(localized: "Снимки"),
        summary: String(localized: "Снимки, текст и QR, закрепы, линейка"),
        symbol: "camera.viewfinder", color: .capture, permissions: [.screenRecording])

    static let styleKey = ModuleDefaults(moduleID: "capture").key("selection")
    static let soundKey = ModuleDefaults(moduleID: "capture").key("sound")
    static var style: SelectionStyle { SelectionStyle(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .frozen }
    static var sound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }

    private var log = Logger(subsystem: "capture", category: "capture")
    private weak var hub: InputHub?
    private var session: SelectionSession?
    private var scroll: ScrollSession?
    private var ruler: RulerSession?
    private let thumbs = ThumbnailCenter()
    private let pins = PinCenter()
    private let editor = EditorCenter()
    private var running = false
    private static var hotkeysRegistered = false
    private static var tempCleared = false
    private var keyToken: InputHandlerToken?
    /// Клавиша сочетания, чьё отпускание тоже наше (нажатие забрал перехватчик).
    private var swallowUp: Int64?
    /// Когда перехватчик последний раз запустил действие — чтобы хоткей не запустил его второй раз.
    private var tapFired: [String: Date] = [:]

    public init() {}

    public var hotkeys: [HotkeyItem] {
        [HotkeyItem(.captureFull, String(localized: "Снимок экрана")), HotkeyItem(.captureArea, String(localized: "Снимок области или окна")),
         HotkeyItem(.captureText, String(localized: "Текст и QR с экрана")), HotkeyItem(.captureScroll, String(localized: "Снимок с прокруткой")),
         HotkeyItem(.captureRuler, String(localized: "Линейка"))]
    }

    public var quickActions: [QuickAction] {
        // Плитка «Снимок» раскрывается во все виды; каждый — после закрытия меню, чтобы оно не попало в кадр.
        func later(_ run: @escaping (CaptureModule) -> Void) -> () -> Void {
            { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if let self { run(self) } } }
        }
        let options = [
            QuickAction(id: "capture.option.area", title: String(localized: "Область или окно"), symbol: "rectangle.dashed",
                        color: .capture, hotkey: .captureArea, run: later { $0.captureArea() }),
            QuickAction(id: "capture.option.full", title: String(localized: "Весь экран"), symbol: "display",
                        color: .capture, hotkey: .captureFull, run: later { $0.captureFull() }),
            QuickAction(id: "capture.option.text", title: String(localized: "Текст и QR с экрана"), symbol: "text.viewfinder",
                        color: .capture, hotkey: .captureText, run: later { $0.captureArea(text: true) }),
            QuickAction(id: "capture.option.scroll", title: String(localized: "Снимок с прокруткой"), symbol: "arrow.up.and.down.text.horizontal",
                        color: .capture, hotkey: .captureScroll, run: later { $0.captureScroll() }),
            QuickAction(id: "capture.option.ruler", title: String(localized: "Линейка"), symbol: "ruler",
                        color: .capture, hotkey: .captureRuler, run: later { $0.openRuler() }),
        ]
        return [QuickAction(id: "capture.area", title: String(localized: "Снимок"), symbol: "camera.viewfinder", color: .capture,
                            hotkey: .captureArea, options: options, run: later { $0.captureArea() })]
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        hub = context.input
        running = true
        // Один раз за запуск, пока ни одного снимка нет: при повторном включении модуля миниатюры
        // ещё могут ссылаться на свои временные файлы.
        if !Self.tempCleared {
            Self.tempCleared = true
            ShotCache.clearTemp()
        }
        thumbs.actions = ShotActions(
            copy: { $0.copy() },
            save: { [weak self] shot in Task { await self?.save(shot) } },
            pin: { [weak self] in self?.pins.pin($0) },
            // Закрыли редактор, ничего не выдав, — миниатюра возвращается, снимок не потерян.
            edit: { [weak self] shot in self?.editor.open(shot, onClosedWithoutExport: { self?.thumbs.show(shot) }) },
            trySave: { [weak self] in await self?.save($0) ?? false },
            pinFrom: { [weak self] shot, card in self?.pins.pin(shot, from: card) })
        editor.onSave = { [weak self] shot in Task { await self?.save(shot) } }
        editor.onPin = { [weak self] in self?.pins.pin($0) }
        pins.onCopy = { $0.copy(); Toasts.shared.show(String(localized: "Снимок скопирован"), on: $0.screen) }
        pins.onSave = { [weak self] shot in Task { await self?.save(shot) } }
        pins.onRecognize = { [weak self] in self?.recognize($0) }
        pins.onEdit = { [weak self] shot, repin, restore in
            self?.editor.open(shot, onPin: repin, onClosed: restore)
        }
        if !Self.hotkeysRegistered {
            Self.hotkeysRegistered = true
            KeyboardShortcuts.onKeyDown(for: .captureFull) { [weak self] in self?.hotkey("full") { $0.captureFull() } }
            KeyboardShortcuts.onKeyDown(for: .captureArea) { [weak self] in self?.hotkey("area") { $0.captureArea() } }
            KeyboardShortcuts.onKeyDown(for: .captureText) { [weak self] in self?.hotkey("text") { $0.captureArea(text: true) } }
            KeyboardShortcuts.onKeyDown(for: .captureScroll) { [weak self] in self?.hotkey("scroll") { $0.captureScroll() } }
            KeyboardShortcuts.onKeyDown(for: .captureRuler) { [weak self] in self?.hotkey("ruler") { $0.openRuler() } }
        }
        Hotkeys.enable(hotkeys.map(\.name))
        // Сочетания ловит и перехватчик: системный хоткей иногда не срабатывает, хотя нажатие до нас дошло
        // (видно по журналу) — тогда приходилось жать два-три раза. Хоткей остаётся запасным путём без перехватчика.
        keyToken = context.input.register(owner: "capture.keys", priority: 1000, events: [.keyDown, .keyUp]) { [weak self] type, event in
            self?.tapKey(type, event) ?? .pass
        }
        return Grabber.permitted ? .running : .limited(String(localized: "Нужна «Запись экрана»"))
    }

    public func deactivate() {
        running = false
        Hotkeys.disable(hotkeys.map(\.name))
        if let keyToken { hub?.unregister(keyToken) }
        keyToken = nil
        swallowUp = nil
        session?.finish(.cancel)
        session = nil
        if let s = scroll {
            s.onFinish = { _, _, _ in }
            s.finish(cancel: true)
        }
        scroll = nil
        ruler?.finish()
        ruler = nil
        thumbs.dismissAll()
    }

    public func settingsView() -> AnyView { AnyView(CaptureSettings()) }

    // MARK: Снимки

    private func permitted() -> Bool {
        guard Grabber.permitted else {
            CGRequestScreenCaptureAccess()
            Toasts.shared.show(String(localized: "Нужна «Запись экрана»"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
            return false
        }
        return true
    }

    /// Действия сочетаний: имя — и что запустить.
    private static let actions: [(name: KeyboardShortcuts.Name, id: String, run: (CaptureModule) -> Void)] = [
        (.captureFull, "full", { $0.captureFull() }),
        (.captureArea, "area", { $0.captureArea() }),
        (.captureText, "text", { $0.captureArea(text: true) }),
        (.captureScroll, "scroll", { $0.captureScroll() }),
        (.captureRuler, "ruler", { $0.openRuler() }),
    ]

    /// Сочетание снимка в перехватчике: забрать нажатие и его отпускание, действие — после возврата.
    private func tapKey(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            if swallowUp == code { swallowUp = nil; return .swallow }
            return .pass
        }
        guard running, type == .keyDown, !Self.recording else { return .pass }
        let f = event.flags
        var mods: NSEvent.ModifierFlags = []
        if f.contains(.maskCommand) { mods.insert(.command) }
        if f.contains(.maskShift) { mods.insert(.shift) }
        if f.contains(.maskAlternate) { mods.insert(.option) }
        if f.contains(.maskControl) { mods.insert(.control) }
        guard !mods.isEmpty else { return .pass }
        let wanted: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        guard let a = Self.actions.first(where: { a in
            guard let s = KeyboardShortcuts.getShortcut(for: a.name) else { return false }
            return Int64(s.carbonKeyCode) == code && s.modifiers.intersection(wanted) == mods
        }), Hotkeys.isLive(a.name) else { return .pass }
        swallowUp = code
        // Зажатое сочетание не открывает действие на каждом повторе.
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return .swallow }
        tapFired[a.id] = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running else { return }
            self.log.notice("keys: \(a.id, privacy: .public)")
            a.run(self)
        }
        return .swallow
    }

    /// В наших настройках записывают сочетание — оно должно дойти до поля записи.
    private static var recording: Bool {
        guard NSApp.isActive, let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is KeyboardShortcuts.RecorderCocoa || (r as? NSTextView)?.delegate is KeyboardShortcuts.RecorderCocoa
    }

    /// Системный хоткей: только если перехватчик это нажатие не поймал (его нет или нет доступа).
    private func hotkey(_ what: String, _ run: (CaptureModule) -> Void) {
        if let t = tapFired[what], Date().timeIntervalSince(t) < 0.5 { return }
        log.notice("hotkey: \(what, privacy: .public)")
        if running { run(self) }
    }

    func captureFull() {
        // Поток снимка с прокруткой знает только окна, что были при его старте: вспышка и карточка вшились бы в кадр.
        guard scroll == nil else {
            Toasts.shared.show(String(localized: "Закончи снимок с прокруткой"), symbol: "arrow.up.and.down.text.horizontal", tint: Palette.warning)
            return
        }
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
        // Во время снимка с прокруткой его Esc и Return не должны достаться новому выделению.
        guard scroll == nil else {
            Toasts.shared.show(String(localized: "Закончи снимок с прокруткой"), symbol: "arrow.up.and.down.text.horizontal", tint: Palette.warning)
            return
        }
        guard permitted(), session == nil, let hub else { return }
        // Открытая линейка забрала бы Esc и пробел у выделения — закрываем её.
        ruler?.finish()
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
        ruler?.finish()
        let begin = { [weak self] (rect: NSRect, screen: NSScreen) in
            guard let self, self.running else { return }
            let s = ScrollSession(hub: hub, rect: rect, screen: screen, log: self.log)
            s.onFinish = { [weak self, weak s] img, rect, screen in
                // Всё нужное от сеанса — до `scroll = nil`: это последняя сильная ссылка на него.
                let debugOutput = s?.debugOutput, hitLimit = s?.hitLimit == true
                let quiet = s?.cancelled != false || s?.broken == true
                guard let self else { return }
                self.scroll = nil
                guard self.running else { return }
                guard let img else {
                    // Отменили или уже сказали, что поток оборвался, — молчим; иначе снимок не сшился.
                    if !quiet { Self.failedScroll(on: screen) }
                    return
                }
                if let path = debugOutput {
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    self.log.notice("scroll: в файл \(img.width)×\(img.height)")
                    return
                }
                self.deliver(Shot(image: img, rect: rect, screen: screen, scale: screen.backingScaleFactor))
                if hitLimit {
                    Toasts.shared.show(String(localized: "Снимок обрезан по высоте"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning, on: screen)
                }
            }
            s.onBroken = { text in
                Toasts.shared.show(text, symbol: "exclamationmark.triangle.fill", tint: Palette.warning, on: screen)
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
            case let .area(rect, screen, _):
                guard Self.scrollable(rect, on: screen) else { Self.failedScroll(on: screen); return }
                begin(rect, screen)
            case let .window(_, rect, screen):
                // Окно, свисающее за край, — только его видимая часть: иначе область вне экрана.
                let r = Grabber.snap(rect, to: screen)
                guard Self.scrollable(r, on: screen) else { Self.failedScroll(on: screen); return }
                begin(r, screen)
            case .cancel: break
            }
        }
    }

    /// Область, которую можно сшивать: не меньше 40 pt по сторонам, а кадр в пикселях — не уже и не ниже,
    /// чем принимает `Stitcher.Frame` (иначе кадры молча отбрасываются и снимка нет).
    private static func scrollable(_ rect: NSRect, on screen: NSScreen) -> Bool {
        let g = Grabber.sourceGeometry(for: rect, on: screen)
        return rect.width >= 40 && rect.height >= 40 && g.width >= Stitcher.Frame.bands && g.height > 32
    }

    private static func failedScroll(on screen: NSScreen) {
        Toasts.shared.show(String(localized: "Снимок не получился"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning, on: screen)
    }

    /// Линейка: экран замирает, замеры поверх него. `images` — тестовые кадры вместо экрана (самопроверка).
    func openRuler(images: [CGDirectDisplayID: CGImage]? = nil) {
        guard scroll == nil, session == nil, ruler == nil, permitted() else { return }
        let r = RulerSession(hub: hub)
        r.onLog = { [log] in log.notice("\($0, privacy: .public)") }
        r.onFinish = { [weak self] in self?.ruler = nil }
        ruler = r
        r.begin(images: images)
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
                    // Снимок окна — в его собственной плотности пикселей, без растяжения и полей.
                    let (img, px) = try await Grabber.window(id)
                    deliver(Shot(image: img, rect: rect, screen: screen, scale: px))
                }
            } catch {
                fail(error)
            }
        }
    }

    /// Снимок готов: звук, вспышка по контуру, миниатюра вылетает в угол; в буфер — когда PNG готов
    /// (кодируется не в главном потоке: иначе на это время замирает ввод во всей системе).
    private func deliver(_ shot: Shot) {
        if Self.sound { NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", byReference: true)?.play() }
        Flash.show(shot.rect)
        thumbs.show(shot)
        shot.copy()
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
                thumbs.showText(title: String(localized: "QR-код скопирован"), body: code, link: link, from: shot.rect, screen: shot.screen)
            } else if !found.text.isEmpty {
                pb.clearContents()
                pb.setString(found.text, forType: .string)
                let lines = found.text.split(separator: "\n").count
                thumbs.showText(title: String(localized: "Текст скопирован · \(lines) строк", comment: "plural"), body: found.text, link: nil,
                                from: shot.rect, screen: shot.screen)
            } else {
                Toasts.shared.show(String(localized: "Текст не найден"), symbol: "text.viewfinder", tint: Palette.warning, on: shot.screen)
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

    /// Сохранить в папку: короткий тост, без карточки (сохранили сами — показывать нечего); ошибка — тост с причиной. true — файл записан.
    @discardableResult
    private func save(_ shot: Shot) async -> Bool {
        do {
            let url = try await CaptureFiles.save(shot)
            // Имя папки — как его показывает Finder.
            let folder = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path)
            Toasts.shared.show(String(localized: "Сохранено в «\(folder)»"), on: shot.screen)
            return true
        } catch {
            let text = (error as? CaptureFiles.SaveError)?.message ?? String(localized: "Не удалось сохранить")
            log.error("Сохранение не удалось: \(error.localizedDescription, privacy: .public)")
            Toasts.shared.show(text, symbol: "exclamationmark.triangle.fill", tint: Palette.warning, on: shot.screen)
            return false
        }
    }

    private func fail(_ error: Error) {
        log.error("Снимок не удался: \(error.localizedDescription, privacy: .public)")
        // Система не дала записать экран (доступ сняли или не подтвердили после обновления):
        // говорим прямо и открываем нужную страницу настроек.
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue {
            Toasts.shared.show(String(localized: "Нет доступа к записи экрана"), symbol: "lock.fill", tint: Palette.warning)
            PermissionCenter.shared.request(.screenRecording)
            return
        }
        let text = (error as? Grabber.Failure).map { String(localized: "Снимок не удался: \($0.message.lowercased())") } ?? String(localized: "Снимок не удался")
        Toasts.shared.show(text, symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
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
            // scrolldone <путь> — готовый снимок текущего сеанса в файл (без пути — как обычно, в буфер)
            guard let s = scroll, s.running else { log.notice("scroll: сеанса нет"); return }
            if p.count > 1 { s.debugOutput = p.dropFirst().joined(separator: " ") }
            s.finish(cancel: false)
        case "ruler": openRuler()
        case "rulerfile":
            // rulerfile <png> — линейка по тестовой картинке (в левом верхнем углу главного экрана, остальное чёрное)
            guard p.count > 1, let s = NSScreen.screens.first, let img = NSImage(contentsOfFile: p.dropFirst().joined(separator: " ")),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let sc = s.backingScaleFactor, w = Int(s.frame.width * sc), h = Int(s.frame.height * sc)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: h - cg.height, width: cg.width, height: cg.height))
            guard let frame = ctx.makeImage() else { return }
            openRuler(images: [s.displayID: frame])
        case "rulermove", "rulerclick":
            // rulermove|rulerclick x y — точки подложки главного экрана (pt, сверху слева)
            guard p.count == 3, let x = Double(p[1]), let y = Double(p[2]), let r = ruler, r.ready else { log.notice("ruler: не готова"); return }
            if p[0] == "rulerclick" { r.debugClick(CGPoint(x: x, y: y)) } else { r.debugMove(CGPoint(x: x, y: y)) }
            log.notice("ruler: живой \(r.debugLive, privacy: .public)")
        case "rulerdrag":
            // rulerdrag x0 y0 x1 y1 [shift] [option]
            guard p.count >= 5, let a = Double(p[1]), let b = Double(p[2]), let c = Double(p[3]), let d = Double(p[4]), let r = ruler, r.ready else { return }
            r.forceShift = p.contains("shift")
            r.forceOption = p.contains("option")
            r.debugDrag(CGPoint(x: a, y: b), CGPoint(x: c, y: d))
            r.forceShift = nil
            r.forceOption = nil
            log.notice("ruler: оставлено \(r.debugPinned.joined(separator: " | "), privacy: .public)")
        case "rulercopy": ruler?.debugKey(8, command: true)
        case "rulerundo": ruler?.debugKey(51, command: false); log.notice("ruler: оставлено \(self.ruler?.debugPinned.count ?? -1)")
        case "rulerwin": log.notice("ruler: окно \(self.ruler?.debugWindowNumber ?? 0)")
        case "rulerclose": ruler?.finish()
        case "windows":
            log.notice("cap: миниатюра \(self.thumbs.debugWindowNumber) закреп \(self.pins.debugWindowNumber)")
        case "ownregion":
            // ownregion <path> — снимок области ровно по окну настроек (только наши пиксели) в файл, не в буфер:
            // проверка, что свои окна снимаются, а служебные окна снимка — нет
            guard p.count > 1 else { return }
            let path = p[1]
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
                  let screen = w.screen else { log.notice("ownregion: окна нет"); return }
            Task {
                do {
                    let img = try await Grabber.region(w.frame, on: screen)
                    let rep = NSBitmapImageRep(cgImage: img)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    log.notice("ownregion: \(img.width)×\(img.height), исключено окон \(CaptureExclusion.windowNumbers.count)")
                } catch { log.notice("ownregion: \(error.localizedDescription, privacy: .public)") }
            }
        case "closeall":
            thumbs.dismissAll(); pins.closeAll()
        default:
            log.notice("cap: неизвестная команда \(arg, privacy: .public)")
        }
    }
}

// MARK: - Настройки

/// Системные сочетания снимков (⌘⇧3, ⌘⇧4): включены — перехватят наши. Та же проверка, что у полей сочетаний,
/// чтобы предупреждение и пометки у полей не расходились.
enum SystemScreenshotKeys {
    static var enabled: Bool {
        [KeyboardShortcuts.Shortcut(.three, modifiers: [.command, .shift]), .init(.four, modifiers: [.command, .shift])]
            .contains { HotkeyConflicts.systemConflict(for: $0) != nil }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

/// Куда macOS кладёт свои снимки (⌘⇧3, ⌘⇧4, ⌘⇧5): ключ `location` в com.apple.screencapture, без него — рабочий стол.
enum SystemScreenshotFolder {
    static let domain = "com.apple.screencapture"

    static func current(in domain: String = domain) -> URL {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let p = CFPreferencesCopyAppValue("location" as CFString, domain as CFString) as? String, !p.isEmpty else {
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    static func set(_ url: URL, in domain: String = domain) {
        // Папки может ещё не быть (наша появляется с первым снимком): в отсутствующую macOS не сохранит.
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        CFPreferencesSetAppValue("location" as CFString, url.path as CFString, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    /// Папка пропала или спрятана в «Библиотеке»: снимки там не найти.
    static func isHidden(_ url: URL) -> Bool {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path + "/"
        let cloud = library + "Mobile Documents/", drives = library + "CloudStorage/"
        let p = url.path + "/"
        if p.hasPrefix(library), !p.hasPrefix(cloud), !p.hasPrefix(drives) { return true }
        return !FileManager.default.fileExists(atPath: url.path)
    }
}

struct CaptureSettings: View {
    @AppStorage(CaptureModule.styleKey) private var style = SelectionStyle.frozen.rawValue
    @AppStorage(CaptureModule.soundKey) private var sound = true
    @AppStorage(ThumbnailCenter.lifetimeKey) private var lifetime = 0
    @AppStorage(CaptureFiles.folderKey) private var folder = ""
    @State private var systemOn = SystemScreenshotKeys.enabled
    @State private var systemFolder = SystemScreenshotFolder.current()

    var body: some View {
        // Без перехвата клавиш esc и пробел при выделении не работают, автопрокрутка — тоже.
        let inputDown = InputHub.shared.state != .running
        Group {
            if systemOn || inputDown {
                SettingsSection {
                    if systemOn {
                        Row(String(localized: "⌘⇧3 и ⌘⇧4 сейчас забирает macOS")) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                        } trailing: {
                            HStack(spacing: Spacing.s) {
                                InfoButton(String(localized: "Открой Клавиатура → Сочетания клавиш → Снимки экрана и сними галочки у ⌘⇧3 и ⌘⇧4."))
                                Button("Открыть") { SystemScreenshotKeys.openSettings() }.buttonStyle(.secondary).fixedSize()
                            }
                        }
                    }
                    if inputDown {
                        Row(String(localized: "Перехват клавиш не работает"), subtitle: String(localized: "Нужен «Универсальный доступ»")) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                        } trailing: {
                            InfoButton(String(localized: "При выделении отмена только правым щелчком, автопрокрутка недоступна."))
                        }
                    }
                }
            }
            SettingsSection(String(localized: "Сочетания")) {
                Row(String(localized: "Снимок экрана")) { EmptyView() } trailing: { HotkeyField(.captureFull, refresh: systemOn) }
                    .task {
                        while !Task.isCancelled {
                            withAnimation { systemOn = SystemScreenshotKeys.enabled }
                            systemFolder = SystemScreenshotFolder.current()
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
                Row(String(localized: "Область или окно")) { EmptyView() } trailing: {
                    HStack(alignment: .top, spacing: Spacing.s) {
                        InfoButton(String(localized: "Пробел переключает на окна, щелчок без протяжки снимает окно под курсором. Отмена: esc или правый щелчок."))
                            .padding(.top, 4)
                        HotkeyField(.captureArea, refresh: systemOn)
                    }
                }
                Row(String(localized: "Текст и QR с экрана"), subtitle: String(localized: "Распознанное сразу в буфере")) { EmptyView() } trailing: {
                    HotkeyField(.captureText, refresh: systemOn)
                }
                Row(String(localized: "Снимок с прокруткой")) { EmptyView() } trailing: { HotkeyField(.captureScroll, refresh: systemOn) }
                Row(String(localized: "Линейка")) { EmptyView() } trailing: {
                    HStack(alignment: .top, spacing: Spacing.s) {
                        InfoButton(String(localized: "Щелчок оставляет замер, протяжка рисует рамку по содержимому, с ⌥ ровно как протянул. С ⇧ замер от точки к точке, ⌘C копирует."))
                            .padding(.top, 4)
                        HotkeyField(.captureRuler, refresh: systemOn)
                    }
                }
            }
            SettingsSection(String(localized: "Снимок")) {
                Row(String(localized: "Выделение"), subtitle: style == SelectionStyle.frozen.rawValue
                    ? String(localized: "Видео и меню не убегут, у курсора лупа")
                    : String(localized: "Кадр в момент отпускания")) { EmptyView() } trailing: {
                    Picker("", selection: $style) {
                        ForEach(SelectionStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row(String(localized: "Карточка снимка"), subtitle: String(localized: "Миниатюра в углу после снимка")) { EmptyView() } trailing: {
                    Picker("", selection: $lifetime) {
                        ForEach(ThumbnailCenter.lifetimeChoices, id: \.seconds) { Text($0.title).tag($0.seconds) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
                Row(String(localized: "Звук затвора")) { EmptyView() } trailing: {
                    Toggle("", isOn: $sound).toggleStyle(TintedToggleStyle()).labelsHidden()
                        .accessibilityLabel("Звук затвора")
                }
            }
            SettingsSection(String(localized: "Куда сохранять"),
                            footer: String(localized: "Действует на новые снимки, старые остаются на месте.")) {
                Row(String(localized: "Снимки приложения"), subtitle: Self.short(CaptureFiles.folder)) { EmptyView() } trailing: {
                    Button("Выбрать…") { choose(from: CaptureFiles.folder) { folder = $0.path } }.buttonStyle(.secondary)
                }
                Row(String(localized: "Снимки macOS"), subtitle: Self.short(systemFolder)) {
                    if SystemScreenshotFolder.isHidden(systemFolder) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                            .help(String(localized: "Эту папку трудно найти: она скрыта или её нет"))
                    }
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        if systemFolder.standardizedFileURL.path != CaptureFiles.folder.standardizedFileURL.path {
                            Button(String(localized: "Туда же")) { setSystem(CaptureFiles.folder) }.buttonStyle(.secondary)
                                .help(String(localized: "Сохранять в ту же папку, что и снимки приложения"))
                        }
                        Button("Выбрать…") { choose(from: systemFolder) { setSystem($0) } }.buttonStyle(.secondary)
                    }
                    .fixedSize()
                }
            }
        }
    }

    private static func short(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private func setSystem(_ url: URL) {
        SystemScreenshotFolder.set(url)
        withAnimation { systemFolder = SystemScreenshotFolder.current() }
    }

    private func choose(from current: URL, _ done: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = current
        panel.prompt = String(localized: "Выбрать")
        if panel.runModal() == .OK, let url = panel.url { done(url) }
    }
}
