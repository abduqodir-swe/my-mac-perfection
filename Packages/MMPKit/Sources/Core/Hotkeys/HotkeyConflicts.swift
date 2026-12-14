import AppKit
import ApplicationServices
import Carbon.HIToolbox
import KeyboardShortcuts
import SwiftUI

/// Чем занято сочетание.
public enum HotkeyConflict: Equatable, Sendable {
    /// Нашим же действием.
    case ours(String)
    /// Системным сочетанием macOS.
    case system(String)
    /// Пунктом меню запущенного приложения.
    case menu(app: String, item: String)
    /// Глобальным хоткеем другого приложения (видно не всегда: только если оно держит сочетание единолично).
    case global

    public var text: String {
        switch self {
        case .ours(let t): String(localized: "Уже стоит на «\(t)»")
        case .system(let t): t == String(localized: "сочетание macOS") ? String(localized: "Системное сочетание macOS") : String(localized: "Системное сочетание macOS: \(t)")
        case .menu(let app, let item): String(localized: "Занято в «\(app)»: \(item)")
        case .global: String(localized: "Занято другим приложением")
        }
    }

    /// Свои и системные — серьёзно (сработает не то); меню — предупреждение (только в том приложении).
    public var severe: Bool {
        switch self {
        case .ours, .system, .global: true
        case .menu: false
        }
    }
}

/// Проверка занятости сочетаний: наши хоткеи, системные (com.apple.symbolichotkeys), пункты меню
/// запущенных приложений (через Accessibility) и пробная единоличная регистрация (Carbon).
public enum HotkeyConflicts {
    /// Все наши хоткеи: приложение + модули. Заполняет приложение при старте.
    public static var allItems: () -> [HotkeyItem] = { Hotkeys.app }

    public static func check(_ name: KeyboardShortcuts.Name) async -> HotkeyConflict? {
        guard let s = KeyboardShortcuts.getShortcut(for: name) else { return nil }
        if let other = allItems().first(where: { $0.name != name && KeyboardShortcuts.getShortcut(for: $0.name) == s }) {
            return .ours(other.title)
        }
        if let sys = systemConflict(for: s) { return .system(sys) }
        let key = UInt16(s.carbonKeyCode), mods = s.modifiers
        if let m = menuConflict(key: key, modifiers: mods, in: await menuIndex()) {
            return .menu(app: m.app, item: m.item)
        }
        if globallyTaken(s, ours: name) { return .global }
        return nil
    }

    // MARK: Системные

    /// Названия частых системных сочетаний (id из com.apple.symbolichotkeys).
    private static let systemNames: [Int: String] = [
        7: String(localized: "фокус на менюбар"), 8: String(localized: "фокус на Dock"), 9: String(localized: "фокус на окно"), 10: String(localized: "фокус на панель инструментов"),
        11: String(localized: "фокус на плавающее окно"), 27: String(localized: "переключение окон"), 28: String(localized: "снимок экрана"), 29: String(localized: "снимок экрана в буфер"),
        30: String(localized: "снимок области"), 31: String(localized: "снимок области в буфер"), 32: "Mission Control", 33: String(localized: "окна приложения"),
        36: String(localized: "показать рабочий стол"), 52: String(localized: "скрыть Dock"), 60: String(localized: "смена раскладки клавиатуры"), 61: String(localized: "следующая раскладка"),
        64: "Spotlight", 65: String(localized: "поиск в Finder"), 79: String(localized: "рабочий стол слева"), 80: String(localized: "рабочий стол слева"),
        81: String(localized: "рабочий стол справа"), 82: String(localized: "рабочий стол справа"), 118: String(localized: "рабочий стол 1"), 119: String(localized: "рабочий стол 2"),
        120: String(localized: "рабочий стол 3"), 160: "Launchpad", 162: String(localized: "Пункт управления"), 163: String(localized: "Центр уведомлений"),
        175: String(localized: "Не беспокоить"), 184: String(localized: "снимок и запись экрана"), 190: String(localized: "Быстрая заметка"),
    ]

    /// Сочетания по умолчанию для id выше: код клавиши и модификаторы Carbon. В плисте хранятся только
    /// изменённые, а включено ли умолчание — знает действующий список macOS; таблица нужна для названия
    /// и для свежей записи плиста без "value" (например, {enabled = 1} у 79–82).
    private static let systemDefaults: [Int: (key: Int, mods: Int)] = [
        7: (120, controlKey), 8: (99, controlKey), 9: (118, controlKey), 10: (96, controlKey), 11: (97, controlKey),
        27: (50, cmdKey), 28: (20, cmdKey | shiftKey), 29: (20, cmdKey | shiftKey | controlKey),
        30: (21, cmdKey | shiftKey), 31: (21, cmdKey | shiftKey | controlKey), 32: (126, controlKey),
        33: (125, controlKey), 36: (103, 0), 52: (2, cmdKey | optionKey), 60: (49, controlKey),
        61: (49, controlKey | optionKey), 64: (49, cmdKey), 65: (49, cmdKey | optionKey), 79: (123, controlKey),
        80: (123, controlKey | shiftKey), 81: (124, controlKey), 82: (124, controlKey | shiftKey),
        118: (18, controlKey), 119: (19, controlKey), 120: (20, controlKey), 184: (23, cmdKey | shiftKey),
    ]

    /// Не из com.apple.symbolichotkeys (пункты меню во всех приложениях), выключить нельзя — действуют всегда.
    private static let fixedSystem: [(key: Int, mods: Int, name: String)] = [
        (3, cmdKey | controlKey, String(localized: "полноэкранный режим")), (12, cmdKey | controlKey, String(localized: "заблокировать экран")),
    ]

    /// Снимок Touch Bar (⇧⌘6, ⌃⇧⌘6): в списке macOS включён и на Mac без Touch Bar, но там ничего не забирает.
    private static let touchBarKeys: [(key: Int, mods: Int)] = [(22, cmdKey | shiftKey), (22, cmdKey | shiftKey | controlKey)]

    /// Touch Bar был только у части MacBook Pro 2016–2022.
    private static let hasTouchBar: Bool = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return false }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return false }
        let model = buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return ["MacBookPro13,2", "MacBookPro13,3", "MacBookPro14,2", "MacBookPro14,3", "MacBookPro15,1", "MacBookPro15,2",
                "MacBookPro15,3", "MacBookPro15,4", "MacBookPro16,1", "MacBookPro16,2", "MacBookPro16,3", "MacBookPro16,4",
                "MacBookPro17,1", "Mac14,7"].contains(model)
    }()

    /// ⌘⌥⌃⇧ в Carbon — по ним и сравниваем.
    private static let carbonMask = cmdKey | optionKey | controlKey | shiftKey
    /// fn в модификаторах Carbon (kEventKeyModifierFnMask).
    private static let fnMask = 1 << 17
    /// Клавиши, у которых fn в событии есть всегда: F1–F20, стрелки, Home/End, PgUp/PgDn, ⌦, Help.
    /// У остальных fn в системном сочетании — отдельное нажатие (fn⌃F), а наши сочетания fn не содержат.
    private static let fnKeys: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
        123, 124, 125, 126, 115, 119, 116, 121, 117, 114,
    ]

    /// Системное сочетание macOS, которое сейчас забирает это сочетание, — его название.
    /// Дёшево: без регистрации хоткеев и обхода меню, можно звать часто.
    public static func systemConflict(for s: KeyboardShortcuts.Shortcut) -> String? {
        let key = s.carbonKeyCode, mods = s.carbonModifiers & carbonMask
        if let f = fixedSystem.first(where: { $0.key == key && $0.mods == mods }) { return f.name }
        let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        // Записи плиста по id: читаются заново каждый раз, поэтому главнее действующего списка,
        // который может ещё не знать о правке в Системных настройках.
        var off = false
        for id in Set(systemDefaults.keys).union(dict.keys.compactMap { Int($0) }) {
            let entry = dict[String(id)] as? [String: Any]
            guard let on = entry?["enabled"] as? Bool,
                  let c = combo(of: entry) ?? systemDefaults[id], c.key == key, c.mods == mods else { continue }
            if on { return systemNames[id] ?? String(localized: "сочетание macOS") }
            off = true
        }
        let touchBar = touchBarKeys.contains { $0.key == key && $0.mods == mods }
        guard !off, !touchBar || hasTouchBar,
              effectiveSystemKeys().contains(where: { $0.key == key && $0.mods == mods }) else { return nil }
        if touchBar { return String(localized: "снимок Touch Bar") }
        // Записи нет — значит, действует умолчание: по нему и название.
        let id = systemDefaults.first { $0.value.key == key && $0.value.mods == mods && dict[String($0.key)] == nil }?.key
        return id.flatMap { systemNames[$0] } ?? String(localized: "сочетание macOS")
    }

    /// Модификаторы для сравнения: ⌘⌥⌃⇧, а сочетанию с настоящим fn — -1 (с нашими не совпадёт).
    private static func comparable(key: Int, mods: Int, fn: Bool) -> Int {
        fn && !fnKeys.contains(key) ? -1 : mods & carbonMask
    }

    /// Сочетание из записи плиста: parameters = [символ, код клавиши, модификаторы NSEvent].
    private static func combo(of entry: [String: Any]?) -> (key: Int, mods: Int)? {
        guard let p = (entry?["value"] as? [String: Any])?["parameters"] as? [Int], p.count >= 3 else { return nil }
        let f = NSEvent.ModifierFlags(rawValue: UInt(p[2]))
        var mods = 0
        if f.contains(.command) { mods |= cmdKey }
        if f.contains(.option) { mods |= optionKey }
        if f.contains(.control) { mods |= controlKey }
        if f.contains(.shift) { mods |= shiftKey }
        return (p[1], comparable(key: p[1], mods: mods, fn: f.contains(.function)))
    }

    /// Действующий список системных сочетаний (с умолчаниями и записями без "value") — только включённые.
    private static func effectiveSystemKeys() -> [(key: Int, mods: Int)] {
        var ref: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&ref) == noErr, let list = ref?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return list.compactMap { e in
            guard (e["kHISymbolicHotKeyEnabled"] as? Bool) == true, let k = e["kHISymbolicHotKeyCode"] as? Int, k != 65535,
                  let m = e["kHISymbolicHotKeyModifiers"] as? Int else { return nil }
            return (k, comparable(key: k, mods: m, fn: m & fnMask != 0))
        }
    }

    // MARK: Меню запущенных приложений

    /// Пункт меню с сочетанием: приложение и путь к пункту.
    nonisolated struct MenuHit: Sendable {
        let app: String
        let item: String
    }

    /// Индекс сочетаний из меню запущенных приложений: один обход на всех (полей с проверкой на экране много —
    /// все ждут одну и ту же сборку, не занимая потоки). Сбрасывается, когда приложения запускаются или
    /// закрываются, и на всякий случай раз в минуту (приложение могло поменять свои меню).
    private static var indexTask: Task<[String: MenuHit], Never>?
    private static var indexBuilt = Date.distantPast
    private static var indexObservers: [NSObjectProtocol] = []

    private static func menuIndex() async -> [String: MenuHit] {
        if indexObservers.isEmpty {
            let nc = NSWorkspace.shared.notificationCenter
            for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                indexObservers.append(nc.addObserver(forName: n, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { HotkeyConflicts.indexTask = nil }
                })
            }
        }
        if let t = indexTask, Date().timeIntervalSince(indexBuilt) < 60 { return await t.value }
        indexBuilt = Date()
        let t = Task.detached(priority: .utility) { buildIndex() }
        indexTask = t
        return await t.value
    }

    private static func menuConflict(key: UInt16, modifiers: NSEvent.ModifierFlags, in items: [String: MenuHit]) -> MenuHit? {
        // Модификаторы AX: 0 — только ⌘; 1 — ⇧, 2 — ⌥, 4 — ⌃, 8 — без ⌘.
        var axMods = 0
        if modifiers.contains(.shift) { axMods |= 1 }
        if modifiers.contains(.option) { axMods |= 2 }
        if modifiers.contains(.control) { axMods |= 4 }
        if !modifiers.contains(.command) { axMods |= 8 }
        return items["k\(key)-\(axMods)"] ?? character(for: key).flatMap { items["c\($0)-\(axMods)"] }
    }

    nonisolated private static func buildIndex() -> [String: MenuHit] {
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [String: MenuHit] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.25)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXMenuBarAttribute as CFString, &bar) == .success, let bar else { continue }
            collect(bar as! AXUIElement, app: app.localizedName ?? String(localized: "приложение"), path: [], depth: 0, into: &out)
        }
        return out
    }

    nonisolated private static func collect(_ e: AXUIElement, app: String, path: [String], depth: Int,
                                            into out: inout [String: MenuHit]) {
        guard depth < 5 else { return }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] {
            // Таймаут — у каждого элемента свой: зависшее приложение не держит обход по 6 с на каждый вызов.
            AXUIElementSetMessagingTimeout(c, 0.25)
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(c, kAXTitleAttribute as CFString, &title)
            let t = (title as? String) ?? ""
            var m: CFTypeRef?
            if !t.isEmpty, AXUIElementCopyAttributeValue(c, "AXMenuItemCmdModifiers" as CFString, &m) == .success,
               let mods = m as? Int {
                var vk: CFTypeRef?, ch: CFTypeRef?
                AXUIElementCopyAttributeValue(c, "AXMenuItemCmdVirtualKey" as CFString, &vk)
                AXUIElementCopyAttributeValue(c, "AXMenuItemCmdChar" as CFString, &ch)
                let entry = MenuHit(app: app, item: (path + [t]).joined(separator: " → "))
                if let k = vk as? Int, out["k\(k)-\(mods)"] == nil { out["k\(k)-\(mods)"] = entry }
                if let s = (ch as? String)?.uppercased(), !s.isEmpty, out["c\(s)-\(mods)"] == nil { out["c\(s)-\(mods)"] = entry }
            }
            collect(c, app: app, path: t.isEmpty ? path : path + [t], depth: depth + 1, into: &out)
        }
    }

    /// Буква/цифра для кода клавиши (ANSI): так меню хранит сочетание.
    nonisolated private static func character(for key: UInt16) -> String? {
        let map: [UInt16: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L",
            46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X",
            16: "Y", 6: "Z", 29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        ]
        return map[key]
    }

    // MARK: Глобальные хоткеи других приложений

    /// Пробная единоличная регистрация: не вышло — сочетание держит кто-то ещё.
    private static func globallyTaken(_ s: KeyboardShortcuts.Shortcut, ours name: KeyboardShortcuts.Name) -> Bool {
        // Своё сочетание, если держим, на время пробы отпускаем, иначе «занято» будет всегда.
        // Не держим (модуль выключен) — и не включаем: иначе оно начнёт глотать нажатия до перезапуска.
        let held = KeyboardShortcuts.isEnabled(for: name)
        if held { KeyboardShortcuts.disable(name) }
        defer { if held { KeyboardShortcuts.enable(name) } }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D4D_5048), id: 9999)   // "MMPH"
        let status = RegisterEventHotKey(UInt32(s.carbonKeyCode), UInt32(s.carbonModifiers), id,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == eventHotKeyExistsErr
    }
}

/// Поле сочетания с проверкой: под ним цветная плашка, если сочетание занято (и кем).
/// `refresh` — повод проверить заново (например, поменялись системные сочетания); проверка полная, не для частого опроса.
public struct HotkeyField: View {
    let name: KeyboardShortcuts.Name
    let refresh: AnyHashable
    @State private var conflict: HotkeyConflict?
    @State private var checking = false
    /// Номер последней проверки: отменённая .task(id:) всё равно дожидается check — её ответ уже не нужен.
    @State private var generation = 0

    public init(_ name: KeyboardShortcuts.Name, refresh: AnyHashable = 0) {
        self.name = name; self.refresh = refresh
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            KeyboardShortcuts.Recorder(for: name) { _ in
                // Recorder регистрирует новое сочетание сразу — у неработающего модуля отпускаем.
                Hotkeys.settle([name])
                Task { await recheck() }
            }
            if let conflict {
                HStack(spacing: 4) {
                    Image(systemName: conflict.severe ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    Text(conflict.text).lineLimit(2).multilineTextAlignment(.trailing)
                }
                .font(Typo.caption)
                .foregroundStyle(conflict.severe ? Palette.danger : Palette.warning)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill((conflict.severe ? Palette.danger : Palette.warning).opacity(0.14)))
                .frame(maxWidth: 260, alignment: .trailing)
                .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
            } else if checking {
                Text("Проверяю…").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .animation(Springs.control, value: conflict)
        .task(id: refresh) { await recheck() }
    }

    private func recheck() async {
        generation += 1
        let g = generation
        checking = true
        let found = await HotkeyConflicts.check(name)
        guard g == generation else { return }   // пока ждали, запустили новую — ответит она
        conflict = found
        checking = false
    }
}
