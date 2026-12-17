import CoreFoundation
import Foundation

/// Свой поток для перехватчиков событий (`CGEventTap`). Система держит каждое событие, пока перехватчик
/// не ответит; на главном потоке любая заминка интерфейса становилась бы задержкой клавиш и мыши во всей
/// системе, а долгая — отключением перехватчика по тайм-ауту. Здесь цикл событий ничем другим не занят.
public nonisolated final class EventTapThread: @unchecked Sendable {
    public static let shared = EventTapThread()

    private var loop: CFRunLoop!

    private init() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            self.loop = CFRunLoopGetCurrent()
            // Порт без событий держит цикл живым, пока перехватчиков нет.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            ready.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "MMP event taps"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    /// Подключить источник перехватчика к потоку (вызывать можно с любого потока).
    public func add(_ source: CFRunLoopSource) {
        CFRunLoopAddSource(loop, source, .commonModes)
        CFRunLoopWakeUp(loop)
    }

    public func remove(_ source: CFRunLoopSource) {
        CFRunLoopRemoveSource(loop, source, .commonModes)
    }
}

/// Одно событие, отданное главному потоку на решение. Поток перехватчика ждёт ответа не дольше срока:
/// не успел главный поток начать — событие уходит в систему как есть, а обработчики его уже не увидят.
/// Начал — дожидаемся конца (обработчики короткие, держала очередь, а не они).
nonisolated final class TapRequest: @unchecked Sendable {
    private enum Stage { case pending, running, cancelled, done }
    private let lock = NSLock()
    private var stage = Stage.pending
    private var keep = true
    private let finished = DispatchSemaphore(value: 0)

    /// Главный поток берётся за событие; false — поздно, событие уже ушло.
    func begin() -> Bool {
        lock.withLock {
            guard stage == .pending else { return false }
            stage = .running
            return true
        }
    }

    func finish(keep k: Bool) {
        lock.withLock { keep = k; stage = .done }
        finished.signal()
    }

    /// Решение обработчиков; nil — главный поток не успел, событие пропускаем без них.
    func wait(timeout: TimeInterval) -> Bool? {
        if finished.wait(timeout: .now() + timeout) == .success { return lock.withLock { keep } }
        let late = lock.withLock { () -> Bool in
            guard stage == .pending else { return false }
            stage = .cancelled
            return true
        }
        if late { return nil }
        finished.wait()
        return lock.withLock { keep }
    }
}
