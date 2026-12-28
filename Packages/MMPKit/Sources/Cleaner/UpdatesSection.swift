import AppKit
import Core
import SwiftUI

/// Раздел «Обновления»: приложения (Sparkle, App Store, программы Homebrew) и формулы Homebrew.
@Observable final class UpdatesModel {
    nonisolated deinit {}
    enum Status: Equatable {
        case working(String), done(String), failed(String)
    }

    private(set) var items: [AppUpdate] = []
    private(set) var loading = false
    private(set) var loaded = false
    var chosen: Set<String> = []
    private(set) var status: [String: Status] = [:]
    var formulasOpen = false
    private(set) var running = false
    /// Последние строки brew — пока идёт команда.
    private(set) var brewLines: [String] = []
    /// Приложения, которые надо закрыть перед обновлением, — вопрос в окне.
    var askQuit: [String]?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var log: (String) -> Void = { _ in }

    var appItems: [AppUpdate] { items.filter { $0.source != .brewFormula } }
    var formulaItems: [AppUpdate] { items.filter { $0.source == .brewFormula } }
    var chosenItems: [AppUpdate] { items.filter { chosen.contains($0.id) && !isDone($0) } }

    func isDone(_ u: AppUpdate) -> Bool { if case .done = status[u.id] { true } else { false } }

    /// refresh — сначала `brew update` (свежие данные Homebrew из сети).
    func load(refresh: Bool = false) {
        task?.cancel()
        loading = true
        status = [:]
        task = Task { [weak self] in
            if refresh, let brew = Brew.path {
                self?.brewLines = ["brew update"]
                _ = await Proc.stream(brew, ["update"], env: Brew.env) { l in Task { @MainActor in self?.append(l) } }
            }
            let brewItems = await Task.detached(priority: .userInitiated) { Brew.outdated() }.value
            let casksInfo = await Task.detached(priority: .utility) { Brew.caskApps() }.value
            let caskApps = casksInfo.apps
            let apps = await Task.detached(priority: .userInitiated) { AppCatalog.apps(sizes: false) }.value
            var other: [AppUpdate] = []
            // Программы, которые brew уже предложил обновить.
            let brewCasks = Set(brewItems.filter { $0.source == .brewCask }.map(\.key))
            await withTaskGroup(of: AppUpdate?.self) { g in
                // Приложения из программ Homebrew обновляет brew — их ленты Sparkle не спрашиваем.
                // Кроме тех, что обновляются сами (`auto_updates`): brew outdated их не показывает.
                for a in apps {
                    if let token = caskApps[a.url.lastPathComponent],
                       !casksInfo.autoUpdates.contains(token) || brewCasks.contains(token) { continue }
                    if a.appStore { g.addTask { await AppStoreCheck.check(a) } } else if Sparkle.feed(a.url) != nil { g.addTask { await Sparkle.check(a) } }
                }
                for await u in g { if let u { other.append(u) } }
            }
            guard let self, !Task.isCancelled else { return }
            // У программ Homebrew — значок установленного приложения.
            let caskByToken = Dictionary(caskApps.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            let casks = brewItems.map { u -> AppUpdate in
                guard u.source == .brewCask, let app = caskByToken[u.key] else { return u }
                let url = AppCatalog.roots.map { $0.appendingPathComponent(app) }.first { FileManager.default.fileExists(atPath: $0.path) }
                return AppUpdate(source: u.source, name: app.replacingOccurrences(of: ".app", with: ""), key: u.key, installed: u.installed,
                                 available: u.available, appURL: url, notesURL: u.notesURL, downloadURL: nil, signature: nil, length: nil)
            }
            self.items = other.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } + casks
            // Сразу отмечены приложения; формулы — нет (их много, обновляются одной командой по желанию).
            self.chosen = Set(self.items.filter { $0.source != .brewFormula }.map(\.id))
            self.loading = false
            self.loaded = true
            self.brewLines = []
            self.log("clean: обновлений приложений \(self.appItems.count), формул \(self.formulaItems.count)")
        }
    }

    func stop() {
        task?.cancel()
        loaded = false
        loading = false
    }

    private func append(_ l: String) {
        brewLines.append(l)
        if brewLines.count > 6 { brewLines.removeFirst(brewLines.count - 6) }
    }

    func toggle(_ u: AppUpdate) {
        if chosen.contains(u.id) { chosen.remove(u.id) } else { chosen.insert(u.id) }
    }

    /// Обновить выбранное. Запущенные приложения Sparkle — сначала вопрос «закрыть?».
    func start() {
        guard !running, !chosenItems.isEmpty else { return }
        let names = chosenItems.filter { $0.source == .sparkle }.compactMap { u in
            NSRunningApplication.runningApplications(withBundleIdentifier: u.key).first.map { _ in u.name }
        }
        if names.isEmpty { Task { await run() } } else { askQuit = names }
    }

    func answer(_ go: Bool) {
        askQuit = nil
        if go { Task { await run() } }
    }

    func run() async {
        running = true
        defer {
            running = false
            brewLines = []
        }
        let list = chosenItems
        // Sparkle — по одному: скачать, проверить, закрыть, заменить, открыть снова.
        for u in list where u.source == .sparkle {
            guard let app = u.appURL else { continue }
            status[u.id] = .working(String(localized: "Готовлю"))
            do {
                let new = try await SparkleInstaller.prepare(u) { s in Task { @MainActor in self.status[u.id] = .working(s) } }
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: u.key)
                for r in running { r.terminate() }
                for _ in 0..<40 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(200)) }
                guard !running.contains(where: { !$0.isTerminated }) else { throw SparkleInstaller.Failure.move(String(localized: "приложение не закрылось")) }
                status[u.id] = .working(String(localized: "Заменяю"))
                _ = try await Task.detached { try SparkleInstaller.replace(app, with: new) }.value
                if !running.isEmpty { _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                status[u.id] = .done(String(localized: "Обновлено до \(u.available)"))
                log("clean: Sparkle \(u.name) обновлено до \(u.available)")
            } catch {
                status[u.id] = .failed("\(error)")
                log("clean: Sparkle \(u.name) — \(error)")
            }
        }
        // Homebrew — одной командой на программы и одной на формулы.
        if let brew = Brew.path {
            for (kind, flag) in [(AppUpdate.Source.brewCask, "--cask"), (.brewFormula, "--formula")] {
                let names = list.filter { $0.source == kind }
                guard !names.isEmpty else { continue }
                for n in names { status[n.id] = .working(String(localized: "Ждёт brew")) }
                brewLines = ["brew upgrade \(flag)"]
                let code = await Proc.stream(brew, ["upgrade", flag] + names.map(\.key), env: Brew.env) { l in
                    Task { @MainActor in
                        self.append(l)
                        if l.hasPrefix("==> Upgrading ") || l.hasPrefix("==> Pouring ") {
                            for n in names where l.contains(n.key) { self.status[n.id] = .working(String(localized: "Обновляю")) }
                        }
                    }
                }
                // Что осталось устаревшим — не обновилось.
                let still = Set(await Task.detached { Brew.outdated() }.value.map(\.id))
                for n in names {
                    status[n.id] = still.contains(n.id) ? .failed(code == 0 ? String(localized: "brew не обновил") : String(localized: "brew: ошибка \(code)")) : .done(String(localized: "Обновлено до \(n.available)"))
                }
                log("clean: brew upgrade \(flag) \(names.count) — код \(code), осталось \(names.filter { still.contains($0.id) }.count)")
            }
        }
        // App Store — открыть страницы, обновляет сам App Store.
        for u in list where u.source == .appStore {
            if let page = u.downloadURL { NSWorkspace.shared.open(page) }
            status[u.id] = .done(String(localized: "Открыто в App Store"))
        }
    }
}

struct UpdatesSection: View {
    @Bindable var updates: UpdatesModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if updates.loaded && updates.items.isEmpty {
                    Text("Всё обновлено").font(Typo.body).foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity).padding(.top, 60)
                }
                if !updates.appItems.isEmpty {
                    Text("ПРИЛОЖЕНИЯ").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                    ForEach(updates.appItems) { u in UpdateRow(updates: updates, item: u) }
                }
                if !updates.formulaItems.isEmpty {
                    Button {
                        withAnimation(Springs.panel) { updates.formulasOpen.toggle() }
                    } label: {
                        HStack {
                            Text("ФОРМУЛЫ HOMEBREW · \(updates.formulaItems.count)").font(.system(size: 10, weight: .semibold))
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(updates.formulasOpen ? 90 : 0))
                            Spacer()
                            let all = updates.formulaItems.allSatisfy { updates.chosen.contains($0.id) }
                            Button(all ? String(localized: "Снять все") : String(localized: "Выбрать все")) {
                                for f in updates.formulaItems { if all { updates.chosen.remove(f.id) } else { updates.chosen.insert(f.id) } }
                            }
                            .buttonStyle(.plain).font(Typo.caption).foregroundStyle(.tint)
                        }
                        .foregroundStyle(Palette.textSecondary).padding(.top, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if updates.formulasOpen {
                        ForEach(updates.formulaItems) { u in UpdateRow(updates: updates, item: u) }
                    }
                }
            }
        }
        .overlay {
            if updates.loading && !updates.loaded { ProgressView().controlSize(.small) }
        }
        .overlay(alignment: .bottom) {
            if !updates.brewLines.isEmpty { BrewLog(lines: updates.brewLines) }
        }
        .onAppear { if !updates.loaded && !updates.loading { updates.load() } }
        .alert("Закрыть приложения?", isPresented: Binding(get: { updates.askQuit != nil }, set: { if !$0 { updates.askQuit = nil } })) {
            Button("Закрыть и обновить") { updates.answer(true) }
            Button("Отмена", role: .cancel) { updates.answer(false) }
        } message: {
            Text("Откроются снова после обновления: \((updates.askQuit ?? []).joined(separator: ", ")).")
        }
    }
}

private struct UpdateRow: View {
    @Bindable var updates: UpdatesModel
    let item: AppUpdate

    var body: some View {
        let on = updates.chosen.contains(item.id)
        let st = updates.status[item.id]
        Button {
            if st == nil { updates.toggle(item) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 14))
                    .foregroundStyle(accentOr(on)).frame(width: 16)
                Group {
                    if let app = item.appURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
                    } else {
                        Image(systemName: item.source == .brewFormula ? "terminal" : "shippingbox")
                            .font(.system(size: 15)).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(Typo.body).lineLimit(1)
                    statusLine(st)
                }
                Spacer(minLength: 6)
                Text(source).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Palette.fill))
            }
            .padding(.horizontal, 8).frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let n = item.notesURL { Button(item.source == .appStore ? String(localized: "Открыть в App Store") : String(localized: "Что нового")) { NSWorkspace.shared.open(n) } }
        }
    }

    private var source: String {
        switch item.source {
        case .sparkle: String(localized: "Сайт разработчика")
        case .appStore: "App Store"
        case .brewCask, .brewFormula: "Homebrew"
        }
    }

    @ViewBuilder private func statusLine(_ st: UpdatesModel.Status?) -> some View {
        switch st {
        case let .working(s)?:
            HStack(spacing: 5) { ProgressView().controlSize(.mini); Text(s) }.font(Typo.caption).foregroundStyle(Palette.textSecondary)
        case let .done(s)?:
            Label(s, systemImage: "checkmark.circle.fill").font(Typo.caption).foregroundStyle(Palette.success)
        case let .failed(s)?:
            Text(s).font(Typo.caption).foregroundStyle(Palette.warning).lineLimit(1).help(s)
        case nil:
            Text("\(item.installed) → \(item.available)").font(Typo.numeric).foregroundStyle(Palette.textSecondary).lineLimit(1)
        }
    }
}

/// Последние строки brew — внизу раздела, пока идёт команда.
struct BrewLog: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Palette.panelSolid))
        .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.panelBorder))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Homebrew

nonisolated struct BrewPackage: Identifiable, Sendable, Hashable {
    let name: String
    let cask: Bool
    let desc: String?
    let version: String
    /// Поставлено по просьбе пользователя (а не как зависимость).
    let onRequest: Bool
    var id: String { (cask ? "cask:" : "formula:") + name }
}

extension Brew {
    nonisolated static func installed() -> [BrewPackage] {
        guard let brew = path, let d = Proc.run(brew, ["info", "--installed", "--json=v2"], timeout: 120, env: env),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [BrewPackage] = []
        for f in j["formulae"] as? [[String: Any]] ?? [] {
            guard let name = f["name"] as? String else { continue }
            let inst = (f["installed"] as? [[String: Any]])?.last
            out.append(BrewPackage(name: name, cask: false, desc: f["desc"] as? String, version: inst?["version"] as? String ?? "",
                                   onRequest: inst?["installed_on_request"] as? Bool ?? true))
        }
        for c in j["casks"] as? [[String: Any]] ?? [] {
            guard let token = c["token"] as? String else { continue }
            out.append(BrewPackage(name: token, cask: true, desc: c["desc"] as? String, version: c["installed"] as? String ?? "", onRequest: true))
        }
        return out.sorted { $0.name < $1.name }
    }

    /// Поиск: имена формул и программ.
    nonisolated static func search(_ q: String) -> [BrewPackage] {
        guard let brew = path else { return [] }
        var out: [BrewPackage] = []
        for (flag, cask) in [("--formula", false), ("--cask", true)] {
            guard let d = Proc.run(brew, ["search", flag, q], timeout: 60, env: env) else { continue }
            for l in String(decoding: d, as: UTF8.self).split(separator: "\n") where !l.hasPrefix("==>") && !l.isEmpty {
                let name = l.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ✔", with: "")
                out.append(BrewPackage(name: name, cask: cask, desc: nil, version: "", onRequest: true))
            }
        }
        return out
    }
}

@Observable final class BrewModel {
    nonisolated deinit {}
    private(set) var installed: [BrewPackage] = []
    private(set) var loading = false
    private(set) var loaded = false
    var query = ""
    private(set) var results: [BrewPackage] = []
    private(set) var searching = false
    var showDeps = false
    private(set) var busy: String?
    private(set) var lines: [String] = []
    var message: String?
    var confirmRemove: BrewPackage?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored var log: (String) -> Void = { _ in }

    var available: Bool { Brew.path != nil }
    var shown: [BrewPackage] { installed.filter { showDeps || $0.onRequest } }
    func isInstalled(_ p: BrewPackage) -> Bool { installed.contains { $0.name == p.name && $0.cask == p.cask } }

    func load() {
        guard available else { loaded = true; return }
        loading = true
        Task {
            let list = await Task.detached(priority: .userInitiated) { Brew.installed() }.value
            installed = list
            loading = false
            loaded = true
        }
    }

    func stop() {
        searchTask?.cancel()
        loaded = false
    }

    /// Поиск — через полсекунды после последней буквы.
    func searchChanged() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let r = await Task.detached(priority: .userInitiated) { Brew.search(q) }.value
            guard !Task.isCancelled else { return }
            results = r
            searching = false
        }
    }

    func install(_ p: BrewPackage) { Task { await run(["install"] + (p.cask ? ["--cask"] : []) + [p.name], p, verb: String(localized: "Установлено")) } }
    func remove(_ p: BrewPackage) { Task { await run(["uninstall"] + (p.cask ? ["--cask"] : []) + [p.name], p, verb: String(localized: "Удалено")) } }

    private func run(_ args: [String], _ p: BrewPackage, verb: String) async {
        guard let brew = Brew.path, busy == nil else { return }
        busy = p.id
        message = nil
        lines = ["brew " + args.joined(separator: " ")]
        let code = await Proc.stream(brew, args, env: Brew.env) { l in
            Task { @MainActor in
                self.lines.append(l)
                if self.lines.count > 6 { self.lines.removeFirst(self.lines.count - 6) }
            }
        }
        let last = lines.last { $0.lowercased().contains("error") } ?? lines.last
        busy = nil
        lines = []
        let failure = last ?? String(localized: "ошибка \(code)")
        message = code == 0 ? "\(verb): \(p.name)" : "brew: \(failure)"
        log("clean: brew \(args.joined(separator: " ")) — код \(code)")
        load()
    }
}

struct BrewSection: View {
    @Bindable var brew: BrewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !brew.available {
                Text("Homebrew не установлен").font(Typo.body).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                    TextField("Найти формулу или программу", text: $brew.query).textFieldStyle(.plain).font(Typo.body)
                        .onChange(of: brew.query) { brew.searchChanged() }
                    if brew.searching { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill))
                HStack {
                    Text(brew.query.count >= 2 ? String(localized: "Найдено \(brew.results.count)") : String(localized: "Установлено \(brew.shown.count)"))
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    if brew.query.count < 2 {
                        Toggle("Зависимости", isOn: $brew.showDeps).toggleStyle(.checkbox).font(Typo.caption)
                    }
                    if let m = brew.message { Text(m).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1) }
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(brew.query.count >= 2 ? brew.results : brew.shown) { p in BrewRow(brew: brew, item: p) }
                    }
                }
                .overlay { if brew.loading && !brew.loaded { ProgressView().controlSize(.small) } }
                .overlay(alignment: .bottom) { if !brew.lines.isEmpty { BrewLog(lines: brew.lines) } }
            }
        }
        .onAppear { if !brew.loaded && !brew.loading { brew.load() } }
        .alert("Удалить \(brew.confirmRemove?.name ?? "")?", isPresented: Binding(get: { brew.confirmRemove != nil }, set: { if !$0 { brew.confirmRemove = nil } })) {
            Button("Удалить", role: .destructive) { if let p = brew.confirmRemove { brew.remove(p) }; brew.confirmRemove = nil }
            Button("Отмена", role: .cancel) { brew.confirmRemove = nil }
        } message: {
            Text("brew uninstall удаляет насовсем, не в Корзину.")
        }
    }
}

private struct BrewRow: View {
    @Bindable var brew: BrewModel
    let item: BrewPackage

    var body: some View {
        let installed = brew.isInstalled(item)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name).font(Typo.body).lineLimit(1)
                    if !item.version.isEmpty { Text(item.version).font(Typo.numeric).foregroundStyle(Palette.textSecondary).lineLimit(1) }
                    if !item.onRequest { Text("зависимость").font(.system(size: 10)).foregroundStyle(Palette.textSecondary) }
                }
                if let d = item.desc { Text(d).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            Text(item.cask ? String(localized: "Программа") : String(localized: "Формула")).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Palette.fill))
            if brew.busy == item.id {
                ProgressView().controlSize(.small).frame(width: 90)
            } else if installed {
                Button("Удалить") { brew.confirmRemove = item }.buttonStyle(.secondary).disabled(brew.busy != nil)
            } else {
                Button("Установить") { brew.install(item) }.buttonStyle(.secondary).disabled(brew.busy != nil)
            }
        }
        .padding(.horizontal, 8).frame(height: 46)
    }
}
