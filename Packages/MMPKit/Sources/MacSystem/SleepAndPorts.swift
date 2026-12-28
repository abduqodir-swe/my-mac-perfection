import AppKit
import Core
import Observation

/// Bluetooth на время сна: Mac засыпает — выключаем (наушники не цепляются к спящему Mac, батарея не тратится),
/// просыпается — включаем, но только если выключали мы.
final class BluetoothSleep {
    nonisolated deinit {}
    static let key = ModuleDefaults(moduleID: "system").key("bluetoothSleep")
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }

    private var observers: [NSObjectProtocol] = []
    private var turnedOff = false
    var log: (String) -> Void = { _ in }

    func start() {
        guard observers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        })
    }

    func stop() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
    }

    func willSleep() {
        guard Self.enabled, BluetoothPower.allowed, BluetoothPower.isOn else { return }
        BluetoothPower.setNow(false)
        turnedOff = true
        log("system: сон — Bluetooth выключен")
    }

    func didWake() {
        guard turnedOff else { return }
        turnedOff = false
        BluetoothPower.setNow(true)
        log("system: пробуждение — Bluetooth включён")
    }
}

extension BluetoothPower {
    /// Сразу, без запроса доступа (во сне спрашивать некого).
    static func setNow(_ on: Bool) {
        guard allowed, let lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY),
              let f = dlsym(lib, "IOBluetoothPreferenceSetControllerPowerState") else { return }
        unsafeBitCast(f, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
    }
}

/// Порт, который кто-то слушает.
nonisolated struct ListeningPort: Identifiable, Hashable, Sendable {
    let port: Int
    let address: String
    let pid: pid_t
    let command: String
    var id: String { "\(pid):\(address):\(port)" }
    /// Слушает только этот Mac (127.0.0.1, ::1) или вся сеть.
    var local: Bool { address.hasPrefix("127.") || address == "[::1]" || address == "localhost" }
}

/// Кто занял порт: что слушает TCP (видно свои процессы — системные без прав администратора не показываются).
@Observable final class Ports {
    nonisolated deinit {}
    private(set) var list: [ListeningPort] = []
    private(set) var loading = false
    var query = ""
    /// Не закрылся по-хорошему — предложить принудительно.
    private(set) var stubborn: Set<pid_t> = []
    @ObservationIgnored var log: (String) -> Void = { _ in }

    var shown: [ListeningPort] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { String($0.port).contains(q) || $0.command.lowercased().contains(q) || name(for: $0).lowercased().contains(q) }
    }

    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var again = false

    func refresh() {
        // Скан уже идёт — повторим сразу после него, а не параллельно.
        guard !scanning else { again = true; return }
        scanning = true
        if !loading { loading = true }
        Task {
            let l = await Task.detached(priority: .utility) { Ports.scan() }.value
            if l != list { list = l }
            loading = false
            scanning = false
            if again { again = false; refresh() }
        }
    }

    nonisolated static func scan() -> [ListeningPort] {
        guard let d = Proc.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"], timeout: 10) else { return [] }
        var out: [ListeningPort] = []
        var seen = Set<String>()
        var pid: pid_t = 0
        var cmd = ""
        for line in String(decoding: d, as: UTF8.self).split(separator: "\n") {
            guard let tag = line.first else { continue }
            let v = String(line.dropFirst())
            switch tag {
            case "p": pid = pid_t(v) ?? 0
            case "c": cmd = v
            case "n":
                guard let colon = v.lastIndex(of: ":"), let port = Int(v[v.index(after: colon)...]) else { continue }
                let addr = String(v[..<colon])
                let p = ListeningPort(port: port, address: addr == "*" ? String(localized: "все адреса") : addr, pid: pid, command: cmd)
                if seen.insert("\(pid):\(port)").inserted { out.append(p) }
            default: break
            }
        }
        return out.sorted { $0.port < $1.port }
    }

    func app(for p: ListeningPort) -> NSRunningApplication? { NSRunningApplication(processIdentifier: p.pid) }
    func name(for p: ListeningPort) -> String { app(for: p)?.localizedName ?? p.command }

    /// Завершить: сначала по-хорошему; через 2 с жив — предложить принудительно.
    func terminate(_ p: ListeningPort, force: Bool = false) {
        let r = kill(p.pid, force ? SIGKILL : SIGTERM)
        log("system: порт \(p.port) — \(force ? "SIGKILL" : "SIGTERM") \(p.command) (\(p.pid)) → \(r)")
        Task {
            try? await Task.sleep(for: .seconds(2))
            if kill(p.pid, 0) == 0 { stubborn.insert(p.pid) } else { stubborn.remove(p.pid) }
            refresh()
        }
    }
}
