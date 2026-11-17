import Darwin
import Foundation
import IOKit
import IOKit.ps
import Observation

/// Заряд батареи и питание.
struct BatteryInfo: Equatable {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    /// Минут до полной / до разряда (nil — система ещё считает).
    var minutesLeft: Int?
    var adapterWatts: Int?
    var cycles: Int?
    /// Здоровье: ёмкость сейчас от новой, %.
    var health: Int?
}

/// Заряд устройства (мышь, клавиатура, наушники).
struct DeviceCharge: Identifiable, Equatable {
    var name: String
    var percent: Int
    var symbol: String
    var id: String { name + symbol }
}

/// Показатели Mac раз в секунду, пока их кто-то смотрит (меню, остров, «Не спать» по нагрузке).
/// Без зрителей — ничего не считает.
@Observable final class Metrics {
    static let historyLength = 60

    private(set) var cpu: Double = 0
    private(set) var cpuHistory: [Double] = []
    private(set) var memUsed: UInt64 = 0
    private(set) var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    private(set) var memHistory: [Double] = []
    private(set) var netIn: Double = 0
    private(set) var netOut: Double = 0
    private(set) var netHistory: [Double] = []
    private(set) var battery: BatteryInfo?
    private(set) var batteryHistory: [Double] = []
    private(set) var devices: [DeviceCharge] = []
    private(set) var topProcesses: [(name: String, cpu: Double)] = []
    /// Когда пришёл последний замер — график плавно едет между замерами.
    private(set) var sampledAt = Date()

    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var prevTicks: (busy: UInt64, total: UInt64)?
    @ObservationIgnored private var prevNet: (rx: UInt64, tx: UInt64, at: Date)?
    @ObservationIgnored private var lastDevices = Date.distantPast
    @ObservationIgnored private var detailViewers = 0

    // MARK: Зрители

    func retain() {
        viewers += 1
        guard timer == nil else { return }
        sample()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func release() {
        viewers = max(viewers - 1, 0)
        guard viewers == 0 else { return }
        timer?.invalidate()
        timer = nil
        prevTicks = nil
        prevNet = nil
    }

    /// Подробности (кто грузит процессор) — отдельно: это запуск `ps`, только пока их смотрят.
    func retainDetails() { detailViewers += 1; refreshTop() }
    func releaseDetails() { detailViewers = max(detailViewers - 1, 0) }

    // MARK: Замер

    func sample() {
        let now = Date()
        if let c = Self.cpuTicks() {
            if let p = prevTicks, c.total > p.total {
                cpu = Double(c.busy - p.busy) / Double(c.total - p.total)
            }
            prevTicks = c
        }
        memUsed = Self.memoryUsed()
        if let n = Self.netBytes() {
            if let p = prevNet {
                let dt = max(now.timeIntervalSince(p.at), 0.2)
                netIn = Double(n.rx &- p.rx) / dt
                netOut = Double(n.tx &- p.tx) / dt
                // Счётчик сбросился (сон, смена сети) — не рисуем всплеск.
                if netIn > 5e9 || netOut > 5e9 { netIn = 0; netOut = 0 }
            }
            prevNet = (n.rx, n.tx, now)
        }
        battery = Self.batteryInfo()
        push(&cpuHistory, cpu)
        push(&memHistory, memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0)
        push(&netHistory, netIn + netOut)
        push(&batteryHistory, Double(battery?.percent ?? 0) / 100)
        sampledAt = now
        if detailViewers > 0, Int(now.timeIntervalSince1970) % 3 == 0 { refreshTop() }
        // Заряд устройств — раз в минуту (наушники узнаются через system_profiler, это не быстро).
        if now.timeIntervalSince(lastDevices) > 60 {
            lastDevices = now
            Task.detached(priority: .utility) {
                let list = Self.deviceCharges()
                await MainActor.run { [weak self] in self?.devices = list }
            }
        }
    }

    private func push(_ a: inout [Double], _ v: Double) {
        a.append(v)
        if a.count > Self.historyLength { a.removeFirst(a.count - Self.historyLength) }
    }

    private func refreshTop() {
        Task.detached(priority: .utility) {
            let list = Self.topCPU()
            await MainActor.run { [weak self] in self?.topProcesses = list }
        }
    }

    // MARK: Источники

    nonisolated static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var n: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for i in 0..<Int(n) {
            let base = i * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let sys = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            busy += user + sys + nice
            total += user + sys + nice + idle
        }
        return (busy, total)
    }

    /// Занятая память — как «Использовано» в Мониторинге системы: память приложений + системная + сжатая.
    nonisolated static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 0 }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    /// Байты через сетевые интерфейсы (Wi-Fi и проводные — en*).
    nonisolated static func netBytes() -> (rx: UInt64, tx: UInt64)? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
                  String(cString: a.pointee.ifa_name).hasPrefix("en"), let data = a.pointee.ifa_data else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            rx += UInt64(d.ifi_ibytes)
            tx += UInt64(d.ifi_obytes)
        }
        return (rx, tx)
    }

    nonisolated static func batteryInfo() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let left = charging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
            let watts = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])?[kIOPSPowerAdapterWattsKey] as? Int
            var info = BatteryInfo(percent: max > 0 ? cur * 100 / max : cur, charging: charging, onAC: onAC,
                                   minutesLeft: (left ?? -1) > 0 ? left : nil, adapterWatts: onAC ? watts : nil)
            // Циклы и здоровье — из реестра батареи.
            let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if svc != 0 {
                defer { IOObjectRelease(svc) }
                func prop(_ k: String) -> Int? { IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int }
                info.cycles = prop("CycleCount")
                // Здоровье — как «Максимальная ёмкость» в настройках: номинальная ёмкость от расчётной.
                let data = IORegistryEntryCreateCFProperty(svc, "BatteryData" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
                let nominal = data?["NominalChargeCapacity"] as? Int ?? prop("NominalChargeCapacity")
                let design = data?["DesignCapacity"] as? Int ?? prop("DesignCapacity")
                if let nominal, let design, design > 0 { info.health = min(nominal * 100 / design, 100) }
            }
            return info
        }
        return nil
    }

    /// Заряд мыши и клавиатуры (IOKit) и наушников (system_profiler).
    nonisolated static func deviceCharges() -> [DeviceCharge] {
        var out: [DeviceCharge] = []
        var it: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &it) == KERN_SUCCESS {
            defer { IOObjectRelease(it) }
            while case let s = IOIteratorNext(it), s != 0 {
                defer { IOObjectRelease(s) }
                func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
                guard let pct = prop("BatteryPercent") as? Int, let name = prop("Product") as? String else { continue }
                let low = name.lowercased()
                let symbol = low.contains("keyboard") ? "keyboard" : low.contains("trackpad") ? "rectangle.and.hand.point.up.left" : "computermouse"
                if !out.contains(where: { $0.name == name }) { out.append(DeviceCharge(name: name, percent: pct, symbol: symbol)) }
            }
        }
        if let d = Proc.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 15),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let bt = (j["SPBluetoothDataType"] as? [[String: Any]])?.first,
           let connected = bt["device_connected"] as? [[String: Any]] {
            for entry in connected {
                for (name, v) in entry {
                    guard let props = v as? [String: Any] else { continue }
                    let levels = props.filter { $0.key.contains("batteryLevel") }.compactMap { Int(($0.value as? String ?? "").filter(\.isNumber)) }
                    guard let pct = levels.min() else { continue }
                    let low = name.lowercased()
                    let symbol = low.contains("airpods") ? "airpods" : low.contains("mouse") ? "computermouse" : low.contains("keyboard") ? "keyboard" : "headphones"
                    if !out.contains(where: { $0.name == name }) { out.append(DeviceCharge(name: name, percent: pct, symbol: symbol)) }
                }
            }
        }
        return out
    }

    /// Пять процессов, больше всех занимающих процессор.
    nonisolated static func topCPU() -> [(name: String, cpu: Double)] {
        guard let d = Proc.run("/bin/ps", ["-Aceo", "pcpu=,comm=", "-r"], timeout: 5) else { return [] }
        return String(decoding: d, as: UTF8.self).split(separator: "\n").prefix(5).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let sp = t.firstIndex(of: " "), let v = Double(t[..<sp].replacingOccurrences(of: ",", with: ".")) else { return nil }
            return (String(t[sp...]).trimmingCharacters(in: .whitespaces), v)
        }
    }
}

/// Запустить программу и дождаться (не дольше `timeout`), вывод — stdout.
nonisolated enum Proc {
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 20) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let h = pipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            box.data = h.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? box.data : nil
    }
}
