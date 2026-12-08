import CoreServices
import Foundation

/// Следит за папками приложений, пока открыто меню: установили или удалили приложение — список обновляется на месте.
/// Правки приходят пачкой (копирование, обновление) — реагируем через секунду после последней.
final class AppFolderWatcher {
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    var onChange: () -> Void = {}

    func start() {
        guard stream == nil else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            // Поток событий — на главной очереди.
            MainActor.assumeIsolated {
                Unmanaged<AppFolderWatcher>.fromOpaque(info).takeUnretainedValue().changed()
            }
        }
        let paths = AppIndex.roots.map(\.0).filter { FileManager.default.fileExists(atPath: $0) } as CFArray
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        pending?.cancel()
        pending = nil
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}
