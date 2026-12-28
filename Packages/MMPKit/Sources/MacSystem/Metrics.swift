import Darwin
import Foundation
import IOKit
import IOKit.ps
import Observation

/// Заряд батареи и питание.
nonisolated struct BatteryInfo: Equatable, Sendable {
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

/// Медленно меняющееся о батарее: адаптер, циклы, здоровье. Читается редко — это реестр и powerd.
nonisolated struct BatteryDetails: Sendable {
    var watts: Int?
    var cycles: Int?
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
/// Без зрителей — ничего не считает. Сводке (лицо в Доке, сводка острова) хватает замера раз в 3 с.
@Observable final class Metrics {
    nonisolated deinit {}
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
    @ObservationIgnored private var glanceViewers = 0
    @ObservationIgnored private var deviceViewers = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var prevTicks: (busy: UInt64, total: UInt64)?
    @ObservationIgnored private var prevNet: (rx: UInt64, tx: UInt64, at: Date)?
    @ObservationIgnored private var lastDevices = Date.distantPast
    @ObservationIgnored private var detailViewers = 0
    /// Замер идёт в фоне — следующий тик его не дублирует.
    @ObservationIgnored private var sampling = false
    /// Растёт при остановке: опоздавший замер от прошлого показа не портит разницу тиков.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var details: BatteryDetails?
    @ObservationIgnored private var lastDetails = Date.distantPast
    /// Наушники (system_profiler) — отдельно и реже: процесс тяжёлый.
    @ObservationIgnored private var bluetooth: [DeviceCharge] = []
    @ObservationIgnored private var lastBluetooth = Date.distantPast
    @ObservationIgnored private var loadingDevices = false

    // MARK: Зрители

    func retain() {
        viewers += 1
        reschedule()
    }

    func release() {
        viewers = max(viewers - 1, 0)
        reschedule()
    }

    /// Только сводка (цифра в Доке или острове): замер раз в 3 с.
    func retainGlance() {
        glanceViewers += 1
        reschedule()
    }

    func releaseGlance() {
        glanceViewers = max(glanceViewers - 1, 0)
        reschedule()
    }

    /// Заряд мыши, клавиатуры и наушников — только пока его показывают.
    func retainDevices() {
        deviceViewers += 1
        if deviceViewers == 1 { refreshDevices(fresh: true) }
    }

    func releaseDevices() { deviceViewers = max(deviceViewers - 1, 0) }

    /// Таймер под самого требовательного зрителя: 1 с, 3 с или стоп.
    private func reschedule() {
        let interval: TimeInterval? = viewers > 0 ? 1 : (glanceViewers > 0 ? 3 : nil)
        if let t = timer, t.timeInterval == interval { return }
        timer?.invalidate()
        timer = nil
        guard let interval else {
            prevTicks = nil
            prevNet = nil
            // Опоздавший замер не применится, а следующий показ замерит сразу.
            generation += 1
            sampling = false
            return
        }
        sample()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Модуль выключен: обнулить всех зрителей и остановить таймер, даже если кто-то забыл release.
    /// Повторное включение начинает счёт с нуля.
    func stopAll() {
        viewers = 0
        glanceViewers = 0
        deviceViewers = 0
        detailViewers = 0
        timer?.invalidate()
        timer = nil
        prevTicks = nil
        prevNet = nil
        // Опоздавший замер не применится, а следующий показ замерит сразу.
        generation += 1
        sampling = false
    }

    /// Подробности (кто грузит процессор) — отдельно: это запуск `ps`, только пока их смотрят.
    func retainDetails() { detailViewers += 1; refreshTop() }
    func releaseDetails() { detailViewers = max(detailViewers - 1, 0) }

    // MARK: Замер

    /// Снятие показателей — в фоне (системные вызовы и IOKit), применение — на главном потоке.
    func sample() {
        guard !sampling else { return }
        sampling = true
        let gen = generation
        let wantDetails = Date().timeIntervalSince(lastDetails) > 120
        let prevPower = battery.map { ($0.onAC, $0.charging) }
        Task { [weak self] in
            let r = await Task.detached(priority: .utility) { Self.read(wantDetails: wantDetails, prevPower: prevPower) }.value
            self?.apply(r, gen: gen)
        }
    }

    /// Сырые показания одного замера.
    nonisolated struct Reading: Sendable {
        var ticks: (busy: UInt64, total: UInt64)?
        var mem: UInt64
        var net: (rx: UInt64, tx: UInt64)?
        var power: BatteryInfo?
        var details: BatteryDetails?
        var at: Date
    }

    nonisolated static func read(wantDetails: Bool, prevPower: (Bool, Bool)?) -> Reading {
        let power = powerSource()
        // Адаптер подключили или сняли — подробности сразу, иначе раз в 2 минуты.
        let changed = power.map { p in prevPower.map { $0.0 != p.onAC || $0.1 != p.charging } ?? true } ?? false
        let det = power != nil && (wantDetails || changed) ? batteryDetails() : nil
        return Reading(ticks: cpuTicks(), mem: memoryUsed(), net: netBytes(), power: power, details: det, at: Date())
    }

    private func apply(_ r: Reading, gen: Int) {
        // Пока замер шёл, все зрители ушли — не трогаем (и флаг нового замера тоже).
        guard gen == generation else { return }
        sampling = false
        guard timer != nil else { return }
        let now = r.at
        if let c = r.ticks {
            if let p = prevTicks, c.total > p.total {
                cpu = Double(c.busy - p.busy) / Double(c.total - p.total)
            }
            prevTicks = c
        }
        memUsed = r.mem
        if let n = r.net {
            if let p = prevNet {
                let dt = max(now.timeIntervalSince(p.at), 0.2)
                netIn = Double(n.rx &- p.rx) / dt
                netOut = Double(n.tx &- p.tx) / dt
                // Счётчик сбросился (сон, смена сети) — не рисуем всплеск.
                if netIn > 5e9 || netOut > 5e9 { netIn = 0; netOut = 0 }
            }
            prevNet = (n.rx, n.tx, now)
        }
        if let d = r.details { details = d; lastDetails = now }
        var b = r.power
        if var p = b {
            p.adapterWatts = p.onAC ? details?.watts : nil
            p.cycles = details?.cycles
            p.health = details?.health
            b = p
        }
        if b != battery { battery = b }
        // Графики рассчитаны на точку в секунду: при замере раз в 3 с (только сводка) историю не пишем.
        if viewers > 0 {
            push(&cpuHistory, cpu)
            push(&memHistory, memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0)
            push(&netHistory, netIn + netOut)
            push(&batteryHistory, Double(battery?.percent ?? 0) / 100)
        }
        sampledAt = now
        if detailViewers > 0, Int(now.timeIntervalSince1970) % 3 == 0 { refreshTop() }
        // Заряд устройств — раз в минуту и только пока его показывают.
        if deviceViewers > 0 { refreshDevices(fresh: false) }
    }

    /// Мышь, клавиатура и наушники — раз в минуту, пока заряд показывают.
    private func refreshDevices(fresh: Bool) {
        let now = Date()
        guard !loadingDevices, now.timeIntervalSince(lastDevices) > 60 || (fresh && now.timeIntervalSince(lastBluetooth) > 60) else { return }
        loadingDevices = true
        lastDevices = now
        let wantBT = now.timeIntervalSince(lastBluetooth) > 60
        if wantBT { lastBluetooth = now }
        Task.detached(priority: .utility) {
            let hid = Self.hidCharges()
            let bt = wantBT ? Self.bluetoothCharges() : nil
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loadingDevices = false
                if let bt { self.bluetooth = bt }
                var list = hid
                for d in self.bluetooth where !list.contains(where: { $0.name == d.name }) { list.append(d) }
                if list != self.devices { self.devices = list }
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

    /// Батарея целиком (быстрая часть и подробности) — для разовых проверок.
    nonisolated static func batteryInfo() -> BatteryInfo? {
        guard var info = powerSource() else { return nil }
        let d = batteryDetails()
        info.adapterWatts = info.onAC ? d.watts : nil
        info.cycles = d.cycles
        info.health = d.health
        return info
    }

    /// Заряд и питание — без адаптера и реестра батареи.
    nonisolated static func powerSource() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let left = charging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
            return BatteryInfo(percent: max > 0 ? cur * 100 / max : cur, charging: charging, onAC: onAC,
                               minutesLeft: (left ?? -1) > 0 ? left : nil)
        }
        return nil
    }

    /// Мощность адаптера, циклы и здоровье: реестр батареи — это не дёшево, читаем редко.
    nonisolated static func batteryDetails() -> BatteryDetails {
        var out = BatteryDetails()
        out.watts = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])?[kIOPSPowerAdapterWattsKey] as? Int
        // Циклы и здоровье — из реестра батареи.
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            func prop(_ k: String) -> Int? { IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int }
            out.cycles = prop("CycleCount")
            // Здоровье — как «Максимальная ёмкость» в настройках: номинальная ёмкость от расчётной.
            let data = IORegistryEntryCreateCFProperty(svc, "BatteryData" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            let nominal = data?["NominalChargeCapacity"] as? Int ?? prop("NominalChargeCapacity")
            let design = data?["DesignCapacity"] as? Int ?? prop("DesignCapacity")
            if let nominal, let design, design > 0 { out.health = min(nominal * 100 / design, 100) }
        }
        return out
    }

    /// Заряд мыши и клавиатуры (IOKit) и наушников (system_profiler).
    nonisolated static func deviceCharges() -> [DeviceCharge] {
        var out = hidCharges()
        for d in bluetoothCharges() where !out.contains(where: { $0.name == d.name }) { out.append(d) }
        return out
    }

    /// Мышь, клавиатура, трекпад — из IOKit, быстро.
    nonisolated static func hidCharges() -> [DeviceCharge] {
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
        return out
    }

    /// Наушники и прочее по Bluetooth — через system_profiler, это не быстро.
    nonisolated static func bluetoothCharges() -> [DeviceCharge] {
        var out: [DeviceCharge] = []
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
