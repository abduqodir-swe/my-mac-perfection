import CoreServices
import Foundation

/// Следит за папками приложений, пока модуль включён: установили или удалили приложение — список обновляется в фоне,
/// и при открытии меню папки заново не обходятся.
/// Правки приходят пачкой (копирование, обновление) — реагируем через секунду после последней.
final class AppFolderWatcher {
    nonisolated deinit {}
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    var onChange: () -> Void = {}
    var running: Bool { stream != nil }
    /// Какие корни реально под наблюдением (несуществующие при запуске не попали).
    private var watched: Set<String> = []

    /// Появилась папка, которой при запуске не было (например, ~/Applications), — нужен перезапуск.
    var missesRoots: Bool {
        running && AppIndex.roots.contains { !watched.contains($0.0) && FileManager.default.fileExists(atPath: $0.0) }
    }

    func start() {
        guard stream == nil else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]
            // Поток событий — на главной очереди.
            MainActor.assumeIsolated {
                let w = Unmanaged<AppFolderWatcher>.fromOpaque(info).takeUnretainedValue()
                // Путей нет (не разобрались) — считаем, что важное изменилось.
                if list.map({ $0.contains(where: AppFolderWatcher.matters) }) ?? (count > 0) { w.changed() }
                // Глубокие правки (дописывается бандл) только откладывают уже назначенный обход.
                else { w.postpone() }
            }
        }
        let roots = AppIndex.roots.map(\.0).filter { FileManager.default.fileExists(atPath: $0) }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
        watched = Set(roots)
    }

    func stop() {
        pending?.cancel()
        pending = nil
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
        watched = []
    }

    /// Важны сами папки, приложения в них и их Contents (Info.plist). Что приложение пишет глубже в свою
    /// папку — не повод обходить всё заново. Путь вне известных корней — на всякий случай важен.
    nonisolated private static func matters(_ path: String) -> Bool {
        var p = path.hasSuffix("/") ? String(path.dropLast()) : path
        // Тот же том данных может прийти полным путём.
        let data = "/System/Volumes/Data"
        if p.hasPrefix(data + "/") { p.removeFirst(data.count) }
        var depth: Int?
        for (root, _) in AppIndex.roots {
            guard p == root || p.hasPrefix(root + "/") else { continue }
            let d = p.dropFirst(root.count).split(separator: "/").count
            depth = min(depth ?? d, d)
        }
        return (depth ?? 0) <= 2
    }

    private func postpone() {
        guard pending != nil else { return }
        changed()
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}
