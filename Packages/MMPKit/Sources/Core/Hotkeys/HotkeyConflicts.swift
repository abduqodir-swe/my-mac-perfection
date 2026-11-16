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
        case .ours(let t): "Уже стоит на «\(t)»"
        case .system(let t): "Системное сочетание macOS: \(t)"
        case .menu(let app, let item): "Занято в «\(app)»: \(item)"
        case .global: "Занято другим приложением"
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
        if let sys = systemConflict(s) { return .system(sys) }
        let key = UInt16(s.carbonKeyCode), mods = s.modifiers
        if let m = await Task.detached(priority: .userInitiated, operation: { menuConflict(key: key, modifiers: mods) }).value {
            return .menu(app: m.app, item: m.item)
        }
        if globallyTaken(s, ours: name) { return .global }
        return nil
    }

    // MARK: Системные

    /// Названия частых системных сочетаний (id из com.apple.symbolichotkeys).
    private static let systemNames: [Int: String] = [
        7: "фокус на менюбар", 8: "фокус на Dock", 9: "фокус на окно", 10: "фокус на панель инструментов",
        11: "фокус на плавающее окно", 27: "переключение окон", 28: "снимок экрана", 29: "снимок экрана в буфер",
        30: "снимок области", 31: "снимок области в буфер", 32: "Mission Control", 33: "окна приложения",
        36: "показать рабочий стол", 52: "Dock", 60: "смена раскладки клавиатуры", 61: "следующая раскладка",
        64: "Spotlight", 65: "поиск в Finder", 79: "рабочий стол слева", 80: "рабочий стол слева",
        81: "рабочий стол справа", 82: "рабочий стол справа", 118: "рабочий стол 1", 119: "рабочий стол 2",
        120: "рабочий стол 3", 160: "Launchpad", 162: "Пункт управления", 163: "Центр уведомлений",
        175: "Не беспокоить", 184: "снимок и запись экрана", 190: "Быстрая заметка",
    ]

    /// Стандартные сочетания macOS: в com.apple.symbolichotkeys хранятся только изменённые,
    /// стандартные там может не быть. Код клавиши → модификаторы → название.
    private static let systemDefaults: [(key: Int, mods: NSEvent.ModifierFlags, name: String)] = [
        (123, [.control], "рабочий стол слева"), (124, [.control], "рабочий стол справа"),
        (126, [.control], "Mission Control"), (125, [.control], "окна приложения"),
        (49, [.command], "Spotlight"), (49, [.control], "смена раскладки клавиатуры"),
        (49, [.control, .option], "следующая раскладка"), (49, [.command, .option], "поиск в Finder"),
        (20, [.command, .shift], "снимок экрана"), (21, [.command, .shift], "снимок области"),
        (23, [.command, .shift], "снимок и запись экрана"), (20, [.command, .shift, .control], "снимок экрана в буфер"),
        (21, [.command, .shift, .control], "снимок области в буфер"), (18, [.control], "рабочий стол 1"),
        (19, [.control], "рабочий стол 2"), (20, [.control], "рабочий стол 3"),
        (3, [.command, .control], "полноэкранный режим"), (2, [.command, .option], "скрыть Dock"),
        (12, [.command, .control], "заблокировать экран"),
    ]

    private static func systemConflict(_ s: KeyboardShortcuts.Shortcut) -> String? {
        let wanted = s.modifiers.intersection([.command, .option, .control, .shift])
        let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        if let d = systemDefaults.first(where: { $0.key == s.carbonKeyCode && $0.mods == wanted }) {
            // Стандартное действует, только пока его не меняли: есть запись — значит выключено или переназначено
            // (переназначенное проверяется ниже по самой записи).
            let ids = systemNames.filter { $0.value == d.name }.map(\.key)
            if ids.isEmpty || ids.contains(where: { dict[String($0)] == nil }) { return d.name }
        }
        for (key, value) in dict {
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool) == true,
                  let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count >= 3,
                  params[1] == s.carbonKeyCode else { continue }
            let mods = NSEvent.ModifierFlags(rawValue: UInt(params[2])).intersection([.command, .option, .control, .shift])
            if mods == wanted { return systemNames[Int(key) ?? -1] ?? "сочетание macOS" }
        }
        return nil
    }

    // MARK: Меню запущенных приложений

    /// Индекс сочетаний из меню запущенных приложений: строится один раз и живёт минуту
    /// (полей с проверкой на экране много — обходить меню всех приложений для каждого дорого).
    nonisolated private static let indexQueue = DispatchQueue(label: "mmp.hotkey-menu-index")
    nonisolated(unsafe) private static var index: (built: Date, items: [String: (app: String, item: String)])?

    nonisolated private static func menuConflict(key: UInt16, modifiers: NSEvent.ModifierFlags) -> (app: String, item: String)? {
        // Модификаторы AX: 0 — только ⌘; 1 — ⇧, 2 — ⌥, 4 — ⌃, 8 — без ⌘.
        var axMods = 0
        if modifiers.contains(.shift) { axMods |= 1 }
        if modifiers.contains(.option) { axMods |= 2 }
        if modifiers.contains(.control) { axMods |= 4 }
        if !modifiers.contains(.command) { axMods |= 8 }
        return indexQueue.sync {
            if index == nil || Date().timeIntervalSince(index!.built) > 60 { index = (Date(), buildIndex()) }
            let items = index!.items
            return items["k\(key)-\(axMods)"] ?? character(for: key).flatMap { items["c\($0)-\(axMods)"] }
        }
    }

    nonisolated private static func buildIndex() -> [String: (app: String, item: String)] {
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [String: (app: String, item: String)] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.25)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXMenuBarAttribute as CFString, &bar) == .success, let bar else { continue }
            collect(bar as! AXUIElement, app: app.localizedName ?? "приложение", path: [], depth: 0, into: &out)
        }
        return out
    }

    nonisolated private static func collect(_ e: AXUIElement, app: String, path: [String], depth: Int,
                                            into out: inout [String: (app: String, item: String)]) {
        guard depth < 5 else { return }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] {
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(c, kAXTitleAttribute as CFString, &title)
            let t = (title as? String) ?? ""
            var m: CFTypeRef?
            if !t.isEmpty, AXUIElementCopyAttributeValue(c, "AXMenuItemCmdModifiers" as CFString, &m) == .success,
               let mods = m as? Int {
                var vk: CFTypeRef?, ch: CFTypeRef?
                AXUIElementCopyAttributeValue(c, "AXMenuItemCmdVirtualKey" as CFString, &vk)
                AXUIElementCopyAttributeValue(c, "AXMenuItemCmdChar" as CFString, &ch)
                let entry = (app, (path + [t]).joined(separator: " → "))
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
        // Своё сочетание мы уже держим сами — на время пробы отпускаем, иначе «занято» будет всегда.
        KeyboardShortcuts.disable(name)
        defer { KeyboardShortcuts.enable(name) }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D4D_5048), id: 9999)   // "MMPH"
        let status = RegisterEventHotKey(UInt32(s.carbonKeyCode), UInt32(s.carbonModifiers), id,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == eventHotKeyExistsErr
    }
}

/// Поле сочетания с проверкой: под ним цветная плашка, если сочетание занято (и кем).
public struct HotkeyField: View {
    let name: KeyboardShortcuts.Name
    @State private var conflict: HotkeyConflict?
    @State private var checking = false

    public init(_ name: KeyboardShortcuts.Name) { self.name = name }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            KeyboardShortcuts.Recorder(for: name) { _ in Task { await recheck() } }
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
        .task { await recheck() }
    }

    private func recheck() async {
        checking = true
        conflict = await HotkeyConflicts.check(name)
        checking = false
    }
}
