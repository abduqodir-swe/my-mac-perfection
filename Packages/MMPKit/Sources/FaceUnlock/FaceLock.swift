import AppKit
import ApplicationServices
import OpenDirectory

/// Экран блокировки: заперт ли он и ввод пароля в него.
nonisolated enum FaceLock {
    /// Спрашиваем систему, а не верим уведомлению: его может прислать любой процесс.
    static var isLocked: Bool { screen == .locked }

    /// `away` — на экране другой пользователь или состояние неизвестно: не заперт и не открыт.
    enum Screen: Sendable { case locked, open, away }
    static var screen: Screen {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any], d["kCGSSessionOnConsoleKey"] as? Bool != false else { return .away }
        return d["CGSSessionScreenIsLocked"] as? Bool == true ? .locked : .open
    }

    /// Печатать больше нельзя: экран открывают. Ставится из любого потока раньше, чем придёт «разблокирован».
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    enum Failure: Error { case notTrusted, noLoginWindow, dismissed }

    /// Ввести пароль и нажать Return. События уходят прямо процессу экрана блокировки: даже если он исчезнет
    /// посреди ввода, в чужое окно не попадёт ни символа. Перед каждой клавишей — проверка, что экран ещё заперт.
    static func type(_ password: Data, stop: Stop) throws {
        guard AXIsProcessTrusted() else { throw Failure.notTrusted }
        // Назваться «com.apple.loginwindow» может любая программа, а лежать в защищённой системной папке — нет.
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow")
            .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/loginwindow.app" })?.processIdentifier
        else { throw Failure.noLoginWindow }
        let source = CGEventSource(stateID: .hidSystemState)

        func key(_ code: CGKeyCode, _ text: [UInt16]? = nil, _ flags: CGEventFlags = []) throws {
            guard !stop.isSet, isLocked else { throw Failure.dismissed }
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { throw Failure.dismissed }
            // Нажатую клавишу отпускаем всегда.
            for e in [down, up] {
                e.flags = flags
                if let text { e.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                e.postToPid(pid)
                usleep(8_000)
            }
        }

        // Случайно нажатое до нас — стереть: ⌘→, ⌘⌫ от раскладки не зависят.
        try key(0x7C, nil, .maskCommand)
        try key(0x33, nil, .maskCommand)
        // По символу за нажатие, в обход раскладки.
        for ch in String(decoding: password, as: UTF8.self) { try key(0, Array(String(ch).utf16)) }
        try key(0x24)
    }

    /// Подходит ли пароль к учётной записи. Спрашиваем у системы до сохранения.
    @concurrent static func verify(_ password: String) async -> Bool {
        guard !password.isEmpty,
              let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil) else { return false }
        return (try? record.verifyPassword(password)) != nil
    }

    /// Меняется от каждого нажатия, клика и движения. Считаем по самим устройствам, а не по сеансу: на экране
    /// блокировки события сеансу не достаются. Место курсора — на случай, если счётчики промолчат.
    static var touches: UInt64 {
        var n: UInt64 = 0
        for state in [CGEventSourceStateID.hidSystemState, .combinedSessionState] {
            for type in [CGEventType.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel] {
                n &+= UInt64(CGEventSource.counterForEventType(state, eventType: type))
            }
        }
        let p = CGEvent(source: nil)?.location ?? .zero
        return n &* 1_000_003 &+ UInt64(bitPattern: Int64(p.x * 8)) &* 31 &+ UInt64(bitPattern: Int64(p.y * 8))
    }
}

/// Место поверх экрана блокировки. Закрытые вызовы SkyLight: если macOS их уберёт, `shared` будет nil —
/// разблокировка останется, пропадёт только картинка.
final class FaceLockSpace {
    nonisolated deinit {}
    static let shared = FaceLockSpace()

    private typealias Main = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Level = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias Add = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private typealias Remove = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private let connection: Int32, space: Int32, add: Add, remove: Remove

    private init?() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
        func call<T>(_ name: String, _ t: T.Type) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: t) } }
        guard let main = call("SLSMainConnectionID", Main.self), let create = call("SLSSpaceCreate", Create.self),
              let level = call("SLSSpaceSetAbsoluteLevel", Level.self), let show = call("SLSShowSpaces", Show.self),
              let add = call("SLSSpaceAddWindowsAndRemoveFromSpaces", Add.self),
              let remove = call("SLSRemoveWindowsFromSpaces", Remove.self) else { return nil }
        self.add = add
        self.remove = remove
        connection = main()
        space = create(connection, 1, 0)
        // 400 — уровень Центра уведомлений при запертом экране.
        _ = level(connection, space, 400)
        _ = show(connection, [space] as CFArray)
    }

    func raise(_ w: NSWindow) { _ = add(connection, space, [w.windowNumber] as CFArray, 7) }
    func lower(_ w: NSWindow) { _ = remove(connection, [w.windowNumber] as CFArray, [space] as CFArray) }
}
