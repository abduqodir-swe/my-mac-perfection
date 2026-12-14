import AppKit
import Core
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import os

/// Папка «Загрузки» в Доке: стопка свежих файлов, полоска идущей загрузки, прыжок по окончании,
/// карточка со всеми файлами по дням.
@Observable final class DownloadsFolder {
    struct File: Identifiable, Hashable {
        let url: URL
        let name: String
        let added: Date
        let size: Int64?
        let kind: String
        var id: String { url.path }
    }

    let watcher: DownloadWatcher
    private(set) var files: [File] = []
    private(set) var thumbs: [String: NSImage] = [:]
    /// Растёт, когда загрузка закончилась: плитка подпрыгивает.
    private(set) var hops = 0
    var query = ""

    @ObservationIgnored private var reloadWork: DispatchWorkItem?
    /// Миниатюры, которые уже просили (размер файла и время запроса): неудачную просим снова,
    /// если файл изменился или прошло 10 с.
    @ObservationIgnored private var thumbAsked: [String: (size: Int64?, at: Date)] = [:]
    @ObservationIgnored private var lastReload = Date.distantPast

    var url: URL { watcher.folderURL }

    init(log: Logger) {
        watcher = DownloadWatcher(log: log)
        watcher.onFolderChange = { [weak self] in self?.scheduleReload() }
        watcher.onFinish = { [weak self] _ in
            guard let self else { return }
            self.reload()
            self.hops += 1
        }
    }

    func start() {
        watcher.start()
        reload()
    }

    func stop() { watcher.stop() }

    /// Перечитать папку не чаще раза в секунду (пока идёт загрузка, события сыплются каждые 0,5 с).
    private func scheduleReload() {
        guard reloadWork == nil else { return }
        let wait = max(0, 1 - Date().timeIntervalSince(lastReload))
        let w = DispatchWorkItem { [weak self] in
            self?.reloadWork = nil
            self?.reload()
        }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    func reload() {
        lastReload = Date()
        let folder = url
        Task {
            let list = await Task.detached { Self.read(folder) }.value
            if list != files { files = list }
            // Миниатюры — у 150 свежих (карточка их показывает); ушедшие выбрасываем, чтобы память не росла.
            let top = list.prefix(150)
            let keep = Set(top.map(\.id))
            if thumbs.keys.contains(where: { !keep.contains($0) }) { thumbs = thumbs.filter { keep.contains($0.key) } }
            thumbAsked = thumbAsked.filter { keep.contains($0.key) }
            let now = Date()
            for f in top where thumbs[f.id] == nil {
                if let a = thumbAsked[f.id], a.size == f.size, now.timeIntervalSince(a.at) < 10 { continue }
                thumbAsked[f.id] = (f.size, now)
                thumbnail(f)
            }
        }
    }

    nonisolated private static func read(_ folder: URL) -> [File] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .isHiddenKey, .localizedNameKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { u -> File? in
            guard !DownloadWatcher.suffixes.contains(u.pathExtension.lowercased()) else { return nil }
            let v = try? u.resourceValues(forKeys: Set(keys))
            return File(url: u, name: v?.localizedName ?? FileManager.default.displayName(atPath: u.path),
                        added: v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast,
                        size: v?.fileSize.map(Int64.init), kind: v?.localizedTypeDescription ?? "")
        }
        .sorted { $0.added > $1.added }
    }

    private func thumbnail(_ f: File) {
        let req = QLThumbnailGenerator.Request(fileAt: f.url, size: CGSize(width: 128, height: 128), scale: 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.thumbs[f.id] = img } }
        }
    }

    func image(_ f: File) -> NSImage { thumbs[f.id] ?? NSWorkspace.shared.icon(forFile: f.url.path) }

    /// Файлы по дням, с поиском.
    var groups: [(String, [File])] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? files : files.filter { $0.name.lowercased().contains(q) }
        let cal = Calendar.current
        var out: [(String, [File])] = []
        for f in list.prefix(300) {
            let title: String
            if cal.isDateInToday(f.added) { title = String(localized: "Сегодня") }
            else if cal.isDateInYesterday(f.added) { title = String(localized: "Вчера") }
            else { title = f.added.formatted(.dateTime.day().month(.wide).year()) }
            if out.last?.0 == title { out[out.count - 1].1.append(f) } else { out.append((title, [f])) }
        }
        return out
    }

    var freeSpace: String? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage.map { Int64($0).humanBytes }
    }

    func open(_ f: File) {
        NSWorkspace.shared.open(f.url)
        DockExtras.shared.closeCard()
    }

    func reveal(_ f: File? = nil) {
        if let f { NSWorkspace.shared.activateFileViewerSelecting([f.url]) } else { NSWorkspace.shared.open(url) }
        DockExtras.shared.closeCard()
    }

    func trash(_ f: File) {
        try? FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
        reload()
    }
}

// MARK: Плитка

/// Папка в полосе: три свежих файла стопкой (или значок папки), под ними — полоска идущей загрузки.
struct DockFolderTile: View {
    @Bindable var model: DockModel
    let folder: DownloadsFolder
    let size: CGFloat
    let labelled: Bool
    let actions: DockActions
    @State private var pressed = false
    @State private var targeted = false

    var body: some View {
        let top = Array(folder.files.prefix(3))
        ZStack {
            if top.isEmpty {
                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.url.path)).resizable().interpolation(.high)
            } else {
                ForEach(Array(top.enumerated().reversed()), id: \.element.id) { i, f in
                    Image(nsImage: folder.image(f))
                        .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: size * 0.78, height: size * 0.78)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .rotationEffect(.degrees(Double(i) * -7))
                        .offset(x: CGFloat(i) * size * 0.05, y: -CGFloat(i) * size * 0.06)
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                }
            }
            if let d = folder.watcher.active.first {
                VStack {
                    Spacer()
                    ProgressPill(progress: d.progress, paused: !model.shown || !model.active)
                        .frame(width: size * 0.82, height: max(5, size * 0.1))
                        .padding(.bottom, size * 0.04)
                }
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.4), value: top.map(\.id))
        .brightness(pressed ? -0.25 : (targeted ? 0.1 : 0))
        .keyframeAnimator(initialValue: 0.0, trigger: folder.hops) { [dir = model.outward(1)] v, y in
            v.offset(x: -dir.width * y, y: -dir.height * y)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-size * 0.42, duration: 0.22)
                CubicKeyframe(0, duration: 0.24)
                CubicKeyframe(-size * 0.14, duration: 0.14)
                CubicKeyframe(0, duration: 0.14)
            }
        }
        .tileLabel(model, labelled ? String(localized: "Загрузки") : nil, size: size)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in pressed = true }
            .onEnded { _ in pressed = false; actions.folderTap() })
        .contextMenu {
            Button(String(localized: "Открыть в Finder")) { folder.reveal() }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.widgetFrames["dock.downloads"] = $0 }
        .accessibilityLabel(String(localized: "Загрузки"))
    }
}

/// Полоска загрузки: доля, а без известного объёма — бегущий отрезок.
private struct ProgressPill: View {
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

// MARK: Карточка

struct DownloadsCard: View {
    @Bindable var folder: DownloadsFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(String(localized: "Поиск"), text: $folder.query).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(folder.watcher.active) { d in
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 22)).foregroundStyle(.blue)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                ProgressPill(progress: d.progress).frame(height: 5)
                                Text(d.total.map { "\(d.bytes.humanBytes) / \($0.humanBytes)" } ?? d.bytes.humanBytes)
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    ForEach(folder.groups, id: \.0) { title, files in
                        Section {
                            ForEach(files) { f in row(f) }
                        } header: {
                            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.001))
                        }
                    }
                    if folder.files.isEmpty {
                        Text(String(localized: "В «Загрузках» пусто")).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
            }
            HStack {
                Text(footer).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Открыть в Finder")) { folder.reveal() }.buttonStyle(.secondary)
            }
        }
    }

    private var footer: String {
        let n = String(localized: "Объектов: \(folder.files.count)")
        return folder.freeSpace.map { String(localized: "\(n) · свободно \($0)") } ?? n
    }

    private func row(_ f: DownloadsFolder.File) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: folder.image(f)).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text([f.kind, f.size.map { $0.humanBytes }, f.added.formatted(date: .omitted, time: .shortened)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 1) { folder.open(f) }
        .onDrag { NSItemProvider(contentsOf: f.url) ?? NSItemProvider() }
        .contextMenu {
            Button(String(localized: "Открыть")) { folder.open(f) }
            Button(String(localized: "Показать в Finder")) { folder.reveal(f) }
            Divider()
            Button(String(localized: "Переместить в корзину")) { folder.trash(f) }
        }
        .help(f.name)
    }
}
