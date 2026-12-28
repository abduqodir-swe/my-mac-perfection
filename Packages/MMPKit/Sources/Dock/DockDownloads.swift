import AppKit
import Core
import SwiftUI
import os

/// «Загрузки» для проводника: стопка свежих файлов, полоска идущей загрузки, прыжок по окончании.
/// Список держится готовым, пока проводник в Доке, — его показывают и значок, и карточка.
@Observable final class DownloadsFolder {
    nonisolated deinit {}
    let watcher: DownloadWatcher
    let listing: FolderListing
    /// Растёт, когда загрузка закончилась: плитка подпрыгивает.
    private(set) var hops = 0

    init(log: Logger) {
        watcher = DownloadWatcher(log: log)
        listing = FolderListing(url: watcher.folderURL, order: .added)
        watcher.onFolderChange = { [weak self] in self?.listing.scheduleReload() }
        watcher.onFinish = { [weak self] _ in
            guard let self else { return }
            self.listing.reload()
            self.hops += 1
        }
    }

    func start() {
        watcher.start()
        listing.reload()
    }

    func stop() { watcher.stop() }
}

/// Полоска загрузки: доля, а без известного объёма — бегущий отрезок.
struct ProgressPill: View {
    let progress: Double?
    /// Не видно (Док спрятан) — бегущий отрезок стоит.
    var paused = false

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.55))
                if let p = progress {
                    Capsule().fill(Color.white).frame(width: max(g.size.height, g.size.width * p))
                        .animation(.linear(duration: 0.5), value: p)
                } else {
                    // Частота экрана, пока видно; спрятан Док или Mac неактивен — стоит.
                    TimelineView(.animation(minimumInterval: nil, paused: paused)) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                        Capsule().fill(Color.white)
                            .frame(width: g.size.width * 0.35)
                            .offset(x: (g.size.width * 1.35) * t - g.size.width * 0.35)
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .padding(1)
    }
}
