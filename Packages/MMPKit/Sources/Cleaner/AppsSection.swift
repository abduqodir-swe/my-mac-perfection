import AppKit
import Core
import SwiftUI

/// Раздел «Приложения»: список установленных и хвосты выбранного.
@Observable final class AppsModel {
    nonisolated deinit {}
    enum Sort: String, CaseIterable { case size, name, used
        var title: String {
            switch self {
            case .size: String(localized: "По размеру")
            case .name: String(localized: "По имени")
            case .used: String(localized: "По давности")
            }
        }
    }

    private(set) var apps: [InstalledApp] = []
    private(set) var loading = false
    private(set) var loaded = false
    var search = ""
    var sort: Sort = .size
    private(set) var selected: InstalledApp?
    private(set) var leftovers: [Leftover] = []
    var chosen: Set<String> = []
    private(set) var finding = false
    /// Есть ещё одна копия с тем же идентификатором: хвосты общие с ней, сразу не отмечены.
    private(set) var otherCopy: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var findTask: Task<Void, Never>?
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    var fullDiskAccess: Bool { PermissionCenter.shared.states[.fullDiskAccess] == .granted }

    var shown: [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.bundleID.localizedCaseInsensitiveContains(q) }
        switch sort {
        case .size: return list.sorted { $0.size > $1.size }
        case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .used: return list.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    /// Список сразу, размеры — следом по одному.
    func load() {
        task?.cancel()
        loading = true
        task = Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) { AppCatalog.apps(sizes: false) }.value
            guard let self, !Task.isCancelled else { return }
            self.apps = list
            self.loaded = true
            for app in list {
                let size = await Task.detached(priority: .utility) { Sizer.size(of: app.url) }.value
                guard !Task.isCancelled else { return }
                if let i = self.apps.firstIndex(where: { $0.id == app.id }) { self.apps[i].size = size }
            }
            self.loading = false
        }
    }

    func stop() {
        task?.cancel()
        findTask?.cancel()
        // Окно закрыли — при следующем открытии список заново (могли поставить или удалить приложения).
        loaded = false
        loading = false
        selected = nil
        leftovers = []
        chosen = []
        otherCopy = nil
    }

    func select(_ app: InstalledApp) {
        guard selected?.id != app.id else { return }
        selected = app
        leftovers = []
        chosen = []
        otherCopy = nil
        finding = true
        let fda = fullDiskAccess
        findTask?.cancel()
        findTask = Task { [weak self] in
            var a = app
            if a.size == 0 { a.size = await Task.detached { Sizer.size(of: app.url) }.value }
            let snapshot = a
            let (found, other) = await Task.detached(priority: .userInitiated) {
                (Leftovers.find(for: snapshot, fullDiskAccess: fda), Leftovers.otherCopy(snapshot.bundleID, except: snapshot.url))
            }.value
            guard let self, !Task.isCancelled, self.selected?.id == app.id else { return }
            self.leftovers = found.sorted { ($0.kind.rawValue, -$0.size) < ($1.kind.rawValue, -$1.size) }
            self.otherCopy = other
            // Сразу отмечено только найденное по идентификатору (не запертое и не общее с другим приложением).
            // Есть вторая копия — только сам пакет: хвосты нужны ей.
            self.chosen = Set(found.filter { $0.exact && !$0.locked && !$0.shared && (other == nil || $0.kind == .app) }.map(\.id))
            self.finding = false
        }
    }

    func toggle(_ l: Leftover) {
        guard !l.locked else { return }
        if chosen.contains(l.id) { chosen.remove(l.id) } else { chosen.insert(l.id) }
    }

    /// Вторая копия нашлась уже при удалении: снять отметки с хвостов и показать предупреждение.
    func foundOtherCopy(_ url: URL) {
        otherCopy = url
        chosen = Set(leftovers.filter { $0.kind == .app && chosen.contains($0.id) }.map(\.id))
    }

    var chosenLeftovers: [Leftover] { leftovers.filter { chosen.contains($0.id) } }
    var chosenSize: Int64 { chosenLeftovers.reduce(0) { $0 + $1.size } }
    var removesApp: Bool { chosenLeftovers.contains { $0.kind == .app } }

    /// Удалено — убрать из списка (или, если удалили только хвосты, найти заново).
    func finished(removedApp: Bool) {
        guard let app = selected else { return }
        if removedApp {
            apps.removeAll { $0.id == app.id }
            selected = nil
            leftovers = []
            chosen = []
            otherCopy = nil
        } else {
            selected = nil
            select(app)
        }
    }

    func icon(_ app: InstalledApp) -> NSImage {
        if let i = icons[app.id] { return i }
        let i = NSWorkspace.shared.icon(forFile: app.url.path)
        icons[app.id] = i
        return i
    }
}

struct AppsSection: View {
    @Bindable var model: CleanerModel

    var body: some View {
        let apps = model.apps
        HStack(alignment: .top, spacing: Spacing.m) {
            AppList(apps: apps)
                .frame(width: 280)
            AppCard(model: model, apps: apps)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { if !apps.loaded && !apps.loading { apps.load() } }
    }
}

private struct AppList: View {
    @Bindable var apps: AppsModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                TextField("Найти приложение", text: $apps.search).textFieldStyle(.plain).font(Typo.body)
                Menu {
                    ForEach(AppsModel.Sort.allCases, id: \.self) { s in Button(s.title) { apps.sort = s } }
                } label: {
                    Image(systemName: "arrow.up.arrow.down").foregroundStyle(Palette.textSecondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(apps.sort.title)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill))
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(apps.shown) { app in AppRow(apps: apps, app: app) }
                }
            }
            .overlay {
                if !apps.loaded { ProgressView().controlSize(.small) }
            }
        }
    }
}

private struct AppRow: View {
    @Bindable var apps: AppsModel
    let app: InstalledApp

    var body: some View {
        let on = apps.selected?.id == app.id
        Button {
            withAnimation(Springs.control) { apps.select(app) }
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: apps.icon(app)).resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(Typo.body).lineLimit(1)
                    Text(app.lastUsed.map { FileScan.relative($0).capitalizedFirst } ?? String(localized: "Не открывалось"))
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(app.size > 0 ? Bytes.text(app.size) : "…").font(Typo.numeric).foregroundStyle(Palette.textSecondary)
            }
            .padding(.horizontal, 8).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Palette.fillStrong : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AppCard: View {
    @Bindable var model: CleanerModel
    @Bindable var apps: AppsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let app = apps.selected {
                HStack(spacing: 12) {
                    Image(nsImage: apps.icon(app)).resizable().frame(width: 44, height: 44)
                        .opacity(model.flying.contains { $0.id == app.url.path } ? 0 : 1)
                        .reportFrame(app.url.path)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(Typo.panelTitle)
                        Text([app.version.map { String(localized: "Версия \($0)") }, app.bundleID, app.appStore ? "App Store" : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                if apps.finding {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
                if let other = apps.otherCopy {
                    HStack(spacing: Spacing.s) {
                        Image(systemName: "square.on.square").foregroundStyle(Palette.warning)
                        Text("Есть ещё одна копия: \(SafePaths.short(other.path)). Хвосты общие с ней — не отмечены").font(Typo.caption).lineLimit(2)
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.warning.opacity(0.12)))
                    .help(other.path)
                }
                if apps.leftovers.contains(where: \.locked) {
                    HStack(spacing: Spacing.s) {
                        Image(systemName: "lock.fill").foregroundStyle(Palette.warning)
                        Text("Нужен «Полный доступ к диску»").font(Typo.caption).lineLimit(2)
                        Spacer()
                        Button("Разрешить") { PermissionCenter.shared.request(.fullDiskAccess) }.buttonStyle(.secondary)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.warning.opacity(0.12)))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        ForEach(Leftover.Kind.allCases, id: \.self) { kind in
                            let list = apps.leftovers.filter { $0.kind == kind }
                            if !list.isEmpty {
                                Text(kind.title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                                    .padding(.top, 4)
                                ForEach(list) { l in LeftoverRow(model: model, apps: apps, app: app, item: l) }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 28)).foregroundStyle(Palette.textSecondary)
                    Text("Выбери приложение слева").font(Typo.body).foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(Spacing.m)
        .cardBackground()
    }
}

private struct LeftoverRow: View {
    @Bindable var model: CleanerModel
    @Bindable var apps: AppsModel
    let app: InstalledApp
    let item: Leftover

    var body: some View {
        let on = apps.chosen.contains(item.id)
        Button {
            apps.toggle(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.locked ? "lock.fill" : on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14)).foregroundStyle(accentOr(on && !item.locked))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.url.lastPathComponent).font(Typo.body).lineLimit(1).truncationMode(.middle)
                    Text(SafePaths.short(item.url.deletingLastPathComponent().path)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .opacity(model.flying.contains { $0.id == item.id } ? 0.3 : 1)
                .reportFrame(item.id)
                Spacer(minLength: 6)
                if !item.exact { badge(String(localized: "По имени"), Palette.warning) }
                if item.shared { badge(String(localized: "Общая"), Palette.warning) }
                if item.needsAdmin { badge(String(localized: "Пароль"), Palette.textSecondary) }
                Text(item.locked ? "—" : Bytes.text(item.size)).font(Typo.numeric).frame(width: 70, alignment: .trailing)
            }
            .padding(.horizontal, 8).frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.locked ? String(localized: "Нужен «Полный доступ к диску»") : item.needsAdmin ? String(localized: "macOS спросит пароль администратора")
            : item.shared ? String(localized: "Эту группу использует и другое приложение") : SafePaths.short(item.url.path))
        .contextMenu {
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        }
    }

    private func badge(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 10, weight: .semibold)).foregroundStyle(c)
            .padding(.horizontal, 7).frame(height: 18)
            .background(Capsule().fill(c.opacity(0.14)))
    }
}
