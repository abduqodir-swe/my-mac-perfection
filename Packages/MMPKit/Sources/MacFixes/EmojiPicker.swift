import AppKit
import ApplicationServices
import Carbon
import Combine
import Core
import SwiftUI
import os

// MARK: - Словарь

/// Эмодзи с названиями: системные (русские и английские, из словаря эмодзи macOS) плюс короткие коды и разговорные слова.
struct EmojiEntry: Identifiable, Equatable {
    let emoji: String
    let en: String
    let ru: String
    var codes: [String]
    var id: String { emoji }
    /// Системное название на языке интерфейса (нет такого — на другом).
    var name: String {
        AppLanguage.current == .en ? (en.isEmpty ? ru : en) : (ru.isEmpty ? en : ru)
    }
    /// Имя для подсказки: короткий код или английское название с подчёркиваниями.
    var code: String { codes.first ?? en.replacingOccurrences(of: " ", with: "_") }
}

enum EmojiIndex {
    nonisolated(unsafe) private static var cache: [EmojiEntry]?

    /// Короткие коды (как в чатах) и разговорные русские слова.
    static let aliases: [String: [String]] = [
        "🔥": ["fire", "огонь", "жара", "топ"], "❤️": ["heart", "love", "сердце", "любовь"], "😂": ["joy", "lol", "смех", "ржу"],
        "🤣": ["rofl", "ржу", "угар"], "👍": ["thumbsup", "+1", "like", "лайк", "класс", "ок"], "👎": ["thumbsdown", "-1", "дизлайк"],
        "🎉": ["tada", "party", "ура", "праздник"], "🚀": ["rocket", "ship", "ракета", "запуск"], "🙏": ["pray", "thanks", "спасибо", "пожалуйста"],
        "😭": ["sob", "плачу", "рыдаю"], "😢": ["cry", "грусть", "грустно"], "💯": ["100", "сто"], "✅": ["check", "done", "готово"],
        "❌": ["x", "нет"], "😊": ["blush", "smile", "улыбка"], "😄": ["smile", "радость"], "😁": ["grin"], "😉": ["wink", "подмиг"],
        "😍": ["heart_eyes", "влюблён"], "😘": ["kiss", "поцелуй", "целую"], "🤔": ["thinking", "хм", "думаю"], "👀": ["eyes", "глаза", "смотрю"],
        "👏": ["clap", "браво", "хлоп"], "💪": ["muscle", "сила"], "👌": ["ok_hand", "ок", "окей"], "👋": ["wave", "hi", "привет", "пока"],
        "🤝": ["handshake", "deal", "сделка"], "✨": ["sparkles", "блеск"], "⭐️": ["star", "звезда"], "⚡️": ["zap", "молния"],
        "💡": ["bulb", "idea", "идея"], "☕️": ["coffee", "кофе"], "🍺": ["beer", "пиво"], "🍕": ["pizza", "пицца"], "🎂": ["cake", "birthday", "торт", "др"],
        "🎁": ["gift", "подарок"], "😎": ["sunglasses", "cool", "круто"], "💀": ["skull", "dead", "капут"], "💩": ["poop"], "👻": ["ghost", "призрак"],
        "🙈": ["see_no_evil", "стыд"], "🐱": ["cat", "кот"], "🐶": ["dog", "собака"], "☀️": ["sun", "солнце"], "🌧️": ["rain", "дождь"],
        "❄️": ["snow", "снег"], "🌙": ["moon", "луна"], "🌈": ["rainbow", "радуга"], "💰": ["money", "деньги"], "💻": ["laptop", "ноут"],
        "📱": ["phone", "телефон"], "🐛": ["bug", "баг"], "🔒": ["lock", "замок"], "🔑": ["key", "ключ"], "🔔": ["bell", "колокольчик"],
        "📅": ["calendar", "календарь"], "⏰": ["alarm", "будильник"], "⏳": ["hourglass", "ждём"], "💔": ["broken_heart", "разбитое"],
        "🤷": ["shrug", "хз"], "🤦": ["facepalm", "фейспалм"], "😡": ["rage", "angry", "злой", "бесит"], "😱": ["scream", "жесть", "ужас"],
        "🤯": ["exploding_head", "мозг", "капец"], "😴": ["sleeping", "сон", "сплю"], "🤒": ["sick", "болею"], "🤓": ["nerd", "ботан"],
        "🤗": ["hugs", "обнимаю"], "🫡": ["salute", "есть"], "😅": ["sweat_smile", "неловко"], "🥰": ["smiling_face_with_hearts", "мило"],
        "🙌": ["raised_hands", "ура"], "👆": ["point_up", "выше"], "👇": ["point_down", "ниже"], "⚠️": ["warning", "внимание"],
        "🥲": ["smiling_tear"], "🫠": ["melting"], "😏": ["smirk", "ухмылка"], "🙃": ["upside_down"], "😇": ["innocent", "ангел"],
        "🏆": ["trophy", "победа", "кубок"], "🎯": ["dart", "цель"], "📌": ["pin", "закреп"], "📝": ["memo", "заметка"], "🧠": ["brain", "мозг"],
    ]

    /// Самые ходовые — чуть выше в выдаче.
    static let popular: [String] = ["🔥", "❤️", "😂", "👍", "🙏", "😍", "😭", "🎉", "✨", "😊", "🤔", "👀", "💯", "🚀", "✅", "😅", "🤣", "😎", "🥰", "🙌", "👏", "💪", "😢", "🤝", "💡"]

    static var all: [EmojiEntry] {
        if let cache { return cache }
        let base = "/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources/"
        func names(_ lang: String) -> [String: String] {
            (NSDictionary(contentsOfFile: base + lang + ".lproj/AppleName.strings") as? [String: String]) ?? [:]
        }
        let en = names("en"), ru = names("ru")
        func strip(_ s: String) -> String { s.replacingOccurrences(of: "\u{FE0F}", with: "") }
        var aliasByBare: [String: [String]] = [:]
        for (e, a) in aliases { aliasByBare[strip(e), default: []] += a }
        var list: [EmojiEntry] = []
        for (e, name) in en {
            list.append(EmojiEntry(emoji: e, en: name.lowercased(), ru: (ru[e] ?? "").lowercased(), codes: aliasByBare[strip(e)] ?? []))
        }
        // Порядок — как в стандартной раскладке Unicode (по кодам): лица сначала.
        list.sort { $0.emoji.unicodeScalars.first!.value < $1.emoji.unicodeScalars.first!.value }
        cache = list
        return list
    }

    /// Поиск: точный код → начало кода или слова названия → вхождение. Свежие и ходовые — выше.
    static func search(_ q: String, recent: [String], limit: Int = 12) -> [EmojiEntry] {
        let q = q.lowercased()
        guard q.count >= 2 else { return [] }
        func words(_ s: String) -> [Substring] { s.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == ":" }) }
        var scored: [(EmojiEntry, Int)] = []
        for e in all {
            var s = 0
            if e.codes.contains(q) { s = 100 }
            else if e.codes.contains(where: { $0.hasPrefix(q) }) { s = 80 }
            else if e.en == q || e.ru == q { s = 90 }
            // Короткий запрос — только целое слово: «кот» — это кот, а не «которому».
            else if words(e.en).contains(where: { q.count >= 4 ? $0.hasPrefix(q) : $0 == q })
                        || words(e.ru).contains(where: { q.count >= 4 ? $0.hasPrefix(q) : $0 == q }) { s = 60 }
            // Середина слова — только с 4 букв: «кот» не должен находить «который».
            else if q.count >= 4, e.en.contains(q) || e.ru.contains(q) { s = 30 }
            guard s > 0 else { continue }
            if let i = recent.firstIndex(of: e.emoji) { s += 25 - min(i, 20) }
            if let i = popular.firstIndex(of: e.emoji) { s += 15 - min(i / 2, 12) }
            // Короткие названия — обычно то, что ищут: «сердце», а не «сердце со стрелой».
            s -= min(e.en.count / 12, 4)
            scored.append((e, s))
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}

// MARK: - Перехват набора

/// «Эмодзи по имени»: набрал «:» в начале слова и пару букв — у курсора сетка 6×2 подходящих эмодзи.
/// Стрелки выбирают, Return или Tab вставляют, Esc закрывает; «:огонь:» сразу вставляет первое совпадение.
@Observable final class EmojiPicker {
    nonisolated deinit {}
    /// Набранное после двоеточия; nil — сейчас не набирают имя.
    private(set) var query: String?
    private(set) var results: [EmojiEntry] = []
    var selected = 0

    @ObservationIgnored private var defaults = ModuleDefaults(moduleID: "macfixes")
    @ObservationIgnored private var log = Log.logger("macfixes")
    @ObservationIgnored private var prevChar: Character = " "
    @ObservationIgnored private var panel: EmojiPanel?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var appObserver: NSObjectProtocol?
    @ObservationIgnored private var swallowUp: Int64?
    /// Метка наших собственных нажатий (стирание и вставка) — перехват их пропускает.
    static let tag: Int64 = 0x4D4D_5045

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("emoji.enabled")
    static let excludedKey = ModuleDefaults(moduleID: "macfixes").key("emoji.excluded")
    static let recentKey = ModuleDefaults(moduleID: "macfixes").key("emoji.recent")
    /// Где у приложения свои подсказки по «:» или где двоеточие — часть команд.
    static let defaultExcluded = ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.Terminal", "com.googlecode.iterm2",
                                  "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty"]

    var isEnabled: Bool { defaults.value("emoji.enabled") as? Bool ?? true }
    static var excluded: [String] {
        get { UserDefaults.standard.stringArray(forKey: excludedKey) ?? defaultExcluded }
        set { UserDefaults.standard.set(newValue, forKey: excludedKey) }
    }
    private var recent: [String] { UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [] }

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    func start() {
        guard mouseMonitor == nil else { return }
        // Щелчок мышью или смена приложения — курсор ушёл, набор имени закончен.
        // Щелчок ставит курсор в новое место (часто в пустое поле) — дальше снова начало слова.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel(); self?.prevChar = " " }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel(); self?.prevChar = " " }
        }
        // Словарь читается один раз заранее — первая подсказка не ждёт.
        DispatchQueue.main.async { _ = EmojiIndex.all }
    }

    func stop() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        appObserver = nil
        cancel()
    }

    func cancel() {
        query = nil
        results = []
        selected = 0
        panel?.hide()
    }

    private enum Key {
        static let ret: Int64 = 36, tab: Int64 = 48, enter: Int64 = 76, esc: Int64 = 53, delete: Int64 = 51
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return .pass }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            if let s = swallowUp, s == code { swallowUp = nil; return .swallow }
            return .pass
        }
        guard type == .keyDown else { return .pass }
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { cancel(); prevChar = " "; return .pass }
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           id == Bundle.main.bundleIdentifier || Self.excluded.contains(id) { cancel(); return .pass }

        let open = query != nil && !results.isEmpty
        // Панель открыта: стрелки, Return/Tab, Esc — наши.
        if open {
            switch code {
            case Key.left: move(-1); swallowUp = code; return .swallow
            case Key.right: move(1); swallowUp = code; return .swallow
            case Key.up: move(-6); swallowUp = code; return .swallow
            case Key.down: move(6); swallowUp = code; return .swallow
            case Key.ret, Key.tab, Key.enter:
                swallowUp = code
                let pick = results[min(selected, results.count - 1)]
                DispatchQueue.main.async { [weak self] in self?.insert(pick) }
                return .swallow
            case Key.esc:
                cancel(); swallowUp = code; return .swallow
            default: break
            }
        }
        if code == Key.delete {
            if var q = query {
                if q.isEmpty { cancel() } else { q.removeLast(); query = q; update() }
            }
            prevChar = " "
            return .pass
        }
        if [Key.left, Key.right, Key.up, Key.down, Key.esc, Key.ret, Key.tab, Key.enter].contains(code) {
            cancel(); prevChar = " "
            return .pass
        }
        guard let ch = Self.character(event) else { return .pass }
        defer { prevChar = ch }
        if ch == ":" {
            if let q = query {
                // «:огонь:» — сразу первое совпадение; двоеточие в приложение не уходит.
                if !q.isEmpty, let first = results.first {
                    swallowUp = code
                    DispatchQueue.main.async { [weak self] in self?.insert(first) }
                    return .swallow
                }
                cancel()
                return .pass
            }
            // Только в начале слова: «10:30» и «https:» не трогаем.
            if prevChar.isWhitespace || "([{\"'«—".contains(prevChar) {
                query = ""
            } else {
                log.info("Эмодзи: «:» не в начале слова (перед ним «\(String(self.prevChar), privacy: .public)»)")
            }
            return .pass
        }
        guard var q = query else { return .pass }
        if ch.isLetter || ch.isNumber || ch == "_" || ch == "+" || ch == "-" {
            q.append(ch)
            query = q
            update()
        } else {
            cancel()
        }
        return .pass
    }

    private static func character(_ event: CGEvent) -> Character? {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &buf)
        guard len > 0 else { return nil }
        return String(utf16CodeUnits: buf, count: len).first
    }

    private func move(_ d: Int) {
        let n = results.count
        guard n > 0 else { return }
        var i = selected + d
        if d == 6 || d == -6 { if i < 0 || i >= n { i = selected } } else { i = (i + n) % n }
        selected = i
    }

    private func update() {
        guard let q = query, q.count >= 2 else { results = []; panel?.hide(); return }
        results = EmojiIndex.search(q, recent: recent)
        selected = 0
        guard !results.isEmpty else { panel?.hide(); return }
        if panel == nil { panel = EmojiPanel(picker: self) }
        let p = Self.caretPoint()
        panel?.show(at: p)
        log.info("Эмодзи: «\(q, privacy: .public)» → \(self.results.count), панель у \(Int(p.x)),\(Int(p.y)) в \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public)")
    }

    /// Стереть «:имя» и вставить эмодзи: ⌫ столько раз, сколько набрано, потом сам символ.
    func insert(_ e: EmojiEntry) {
        guard let q = query else { return }
        let count = q.count + 1
        cancel()
        prevChar = " "
        let src = CGEventSource(stateID: .hidSystemState)
        func post(_ ev: CGEvent?) {
            ev?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
            ev?.flags = []
            ev?.post(tap: .cghidEventTap)
        }
        for _ in 0..<count {
            post(CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(Key.delete), keyDown: true))
            post(CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(Key.delete), keyDown: false))
        }
        let units = Array(e.emoji.utf16)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            ev?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(ev)
        }
        var r = recent.filter { $0 != e.emoji }
        r.insert(e.emoji, at: 0)
        UserDefaults.standard.set(Array(r.prefix(30)), forKey: Self.recentKey)
        log.info("Эмодзи по имени: \(e.code, privacy: .public)")
    }

    /// Щелчок по эмодзи в сетке.
    func pick(_ i: Int) {
        guard results.indices.contains(i) else { return }
        insert(results[i])
    }

    /// Где текстовый курсор (в координатах Cocoa); не узнать — под мышью.
    static func caretPoint() -> NSPoint {
        let fallback = NSEvent.mouseLocation
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return fallback }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let raw = v, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return fallback }
        let el = raw as! AXUIElement
        // Таймаут на приложении сфокусированный элемент не наследует — ставим и на нём.
        AXUIElementSetMessagingTimeout(el, 0.06)
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rv = rangeRef, CFGetTypeID(rv) == AXValueGetTypeID() else { return fallback }
        var range = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &range) else { return fallback }
        // Рамка последнего набранного символа: у пустого выделения своей рамки часто нет.
        var r = CFRange(location: max(range.location - 1, 0), length: 1)
        guard let arg = AXValueCreate(.cfRange, &r) else { return fallback }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, arg, &boundsRef) == .success,
              let bv = boundsRef, CFGetTypeID(bv) == AXValueGetTypeID() else { return fallback }
        var rect = CGRect.zero
        guard AXValueGetValue(bv as! AXValue, .cgRect, &rect) else { return fallback }
        guard rect.width >= 0, rect.height > 0, rect.height < 200 else { return fallback }
        // AX — от левого верхнего угла главного экрана; Cocoa — от левого нижнего.
        let mainH = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: rect.maxX, y: mainH - rect.maxY)
    }
}

// MARK: - Панель

/// Панель не берёт фокус: печатать дальше можно, щелчок по эмодзи вставляет его.
private final class EmojiNSPanel: NSPanel {
    nonisolated deinit {}
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class EmojiPanel {
    nonisolated deinit {}
    private let panel: EmojiNSPanel
    static let size = NSSize(width: 6 * 40 + 2 * 6 + 12, height: 2 * 40 + 2 + 30 + 12)

    init(picker: EmojiPicker) {
        panel = EmojiNSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: EmojiGrid(picker: picker))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Под курсором с небольшим зазором; у нижнего края экрана — над ним.
    func show(at p: NSPoint) {
        let s = Self.size
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: p.x - 18, y: p.y - s.height - 6)
        if origin.y < vf.minY { origin.y = p.y + 24 }
        origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - s.width - 4)
        panel.setFrameOrigin(origin)
        if !panel.isVisible {
            panel.appearance = PanelStyle.appearance
            panel.orderFrontRegardless()
        }
    }

    func hide() { panel.orderOut(nil) }
}

/// Сетка 6×2: выбранный — в золотой рамке; снизу код, русское название и сколько всего нашлось.
private struct EmojiGrid: View {
    let picker: EmojiPicker

    var body: some View { EmojiCells(picker: picker).panelLook() }
}

private struct EmojiCells: View {
    let picker: EmojiPicker
    @Environment(\.themeStyle) private var style

    var body: some View {
        let list = picker.results
        let sel = min(picker.selected, max(list.count - 1, 0))
        VStack(alignment: .leading, spacing: 4) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 2), count: 6), spacing: 2) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                    Text(e.emoji).font(.system(size: 24))
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: cell, style: .continuous).fill(fill(i == sel)))
                        .overlay(RoundedRectangle(cornerRadius: cell, style: .continuous).strokeBorder(Palette.accent, lineWidth: i == sel && style != .native ? 1.5 : 0))
                        .scaleEffect(i == sel && style != .native ? 1.06 : 1)
                        .contentShape(Rectangle())
                        .onTapGesture { picker.pick(i) }
                }
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: sel)
            if list.indices.contains(sel) {
                let e = list[sel]
                HStack(spacing: 6) {
                    Text(":\(e.code):").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                    Text(e.name).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(list.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                .padding(.horizontal, 4)
                .frame(height: 22)
            }
        }
        .padding(6)
        .frame(width: EmojiPanel.size.width, height: EmojiPanel.size.height, alignment: .topLeading)
        .modifier(EmojiBackground())
    }

    private var cell: CGFloat { style == .native ? 6 : 9 }

    private func fill(_ selected: Bool) -> Color {
        guard selected else { return .clear }
        return style == .native ? Color(nsColor: .selectedContentBackgroundColor) : Color.white.opacity(0.16)
    }
}

private struct EmojiBackground: ViewModifier {
    @Environment(\.themeStyle) private var style

    @ViewBuilder func body(content: Content) -> some View {
        if style == .native {
            content.systemSurface(radius: 10)
        } else {
            content
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0x2A2A2F)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        }
    }
}

// MARK: - Настройки

struct EmojiSection: View {
    @State private var excluded = EmojiPicker.excluded

    var body: some View {
        Row(String(localized: "Не подсказывать в")) {
            EmptyView()
        } trailing: {
            Menu("Добавить") {
                ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !excluded.contains($0.bundleIdentifier ?? "") }, id: \.processIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                        if let id = app.bundleIdentifier { excluded.append(id); EmojiPicker.excluded = excluded }
                    }
                }
            }
            .menuStyle(.button).fixedSize()
        }
        ForEach(excluded, id: \.self) { id in
            Row(Self.name(id)) { EmptyView() } trailing: {
                Button { excluded.removeAll { $0 == id }; EmojiPicker.excluded = excluded } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(Palette.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Убрать")
            }
        }
    }

    static func name(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

/// «Защищённый ввод»: пока он включён, macOS не показывает нажатия ни одному перехватчику —
/// эмодзи, Finder-фиксы и защита от ⌘Q молчат. Обычно его держит поле пароля; бывает, что «залипает» у экрана входа.
enum SecureInput {
    static var isOn: Bool { IsSecureEventInputEnabled() }

    /// Процесс, который держит защищённый ввод, если macOS это сообщает.
    static var holderPID: pid_t? {
        guard let root = IORegistryGetRootEntry(kIOMainPortDefault) as io_registry_entry_t?,
              let v = IORegistryEntrySearchCFProperty(root, kIOServicePlane, "IOConsoleUsers" as CFString, kCFAllocatorDefault,
                                                      IOOptionBits(kIORegistryIterateRecursively)) as? [[String: Any]] else { return nil }
        for user in v {
            if let pid = user["kCGSSessionSecureInputPID"] as? Int { return pid_t(pid) }
        }
        return nil
    }

    /// Его имя.
    static var holder: String? {
        guard let pid = holderPID else { return nil }
        if let app = NSRunningApplication(processIdentifier: pid) { return app.localizedName ?? app.bundleIdentifier }
        var buf = [CChar](repeating: 0, count: 1024)
        guard proc_pidpath(pid, &buf, 1024) > 0 else { return nil }
        let path = String(decoding: buf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }
}

/// Предупреждение в настройках, пока защищённый ввод включён.
struct SecureInputBanner: View {
    @State private var on = SecureInput.isOn
    @State private var holder = SecureInput.holder
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if on {
                SettingsSection {
                    Row(String(localized: "Защищённый ввод включён"), subtitle: holder.map { String(localized: "Держит «\($0)»") }) {
                        StatusDot(Palette.warning)
                    } trailing: {
                        InfoButton(holder == nil || holder == "loginwindow"
                            ? String(localized: "Пока он включён, эмодзи, фиксы Finder и защита от ⌘Q не видят нажатий. Если ты не в поле пароля, заблокируй экран клавишами ⌃⌘Q и войди снова.")
                            : String(localized: "Пока он включён, эмодзи, фиксы Finder и защита от ⌘Q не видят нажатий. Открой эту программу и щёлкни вне поля пароля; не помогло — перезапусти её."))
                    }
                }
            }
        }
        .onReceive(timer) { _ in
            on = SecureInput.isOn
            holder = on ? SecureInput.holder : nil
        }
    }
}
