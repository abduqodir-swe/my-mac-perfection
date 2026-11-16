import AppKit
import Core
import SwiftUI
import os

/// «Приложения»: очистка места (dev-мусор, кеши, большие файлы, дубликаты). Только в Корзину, с отменой.
/// Позже здесь же деинсталлятор и обновления приложений.
public final class CleanerModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "cleaner", name: "Приложения",
        summary: "Очистка места: dev-мусор, кеши — только в Корзину, с отменой",
        symbol: "bubbles.and.sparkles", color: .cleaner)

    private var log = Logger(subsystem: "cleaner", category: "cleaner")
    private let window = CleanerWindow()
    private var running = false

    public init() {}

    public var quickActions: [QuickAction] {
        [QuickAction(id: "cleaner.open", title: "Очистка", symbol: "bubbles.and.sparkles", color: .cleaner) { [weak self] in
            self?.open()
        }]
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        window.model.log = { [log] in log.notice("\($0, privacy: .public)") }
        running = true
        return .running
    }

    public func deactivate() {
        running = false
        window.close()
    }

    func open() {
        guard running else { return }
        window.open()
    }

    public func settingsView() -> AnyView { AnyView(CleanerSettings(open: { [weak self] in self?.open() })) }

    // MARK: Самопроверка

    /// open | close | scan (без окна: итоги в лог) | win | selftest (своя тестовая папка: в Корзину и обратно)
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "open": open()
        case "close": window.close()
        case "win": log.notice("clean: окно \(self.window.windowNumber)")
        case "section":
            // section overview|dev|caches
            guard p.count > 1 else { return }
            window.model.section = CleanCategory(rawValue: p[1]).map { .category($0) } ?? .overview
        case "scan":
            Task {
                let t0 = Date()
                var all: [CleanItem] = []
                for await i in Scanner.run() { all.append(i) }
                all.sort { $0.size > $1.size }
                for c in CleanCategory.allCases {
                    let l = all.filter { $0.category == c }
                    guard !l.isEmpty else { continue }
                    log.notice("clean: \(c.title, privacy: .public) — \(l.count) строк, \(Bytes.text(l.reduce(0) { $0 + $1.size }), privacy: .public)")
                }
                for i in all.prefix(12) {
                    log.notice("clean:   \(Bytes.text(i.size), privacy: .public) \(i.title, privacy: .public) [\(i.safety == .safe ? "safe" : "review", privacy: .public)] \(i.urls.count) путей")
                }
                log.notice("clean: поиск \(String(format: "%.1f", Date().timeIntervalSince(t0)), privacy: .public) с")
            }
        case "selftest": selftest(log: log)
        case "demo":
            // demo — 6 тестовых папок в ~/Library/Caches/mmp-cleaner-demo, только они в списке и выбраны
            let base = SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-demo")
            try? FileManager.default.removeItem(at: base)
            var list: [CleanItem] = []
            for (i, mb) in [40, 24, 12, 8, 4, 2].enumerated() {
                let d = base.appendingPathComponent("test\(i + 1)")
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                try? Data(repeating: UInt8(i), count: mb * 1024 * 1024).write(to: d.appendingPathComponent("blob"))
                var item = CleanItem(category: i % 2 == 0 ? .caches : .dev, title: "Тестовая папка \(i + 1)", reason: "Самопроверка очистки",
                                     safety: .safe, urls: [d])
                item.size = Sizer.size(of: d)
                list.append(item)
            }
            window.model.debugShow(list, section: p.count > 1 && p[1] == "overview" ? .overview : .category(.caches))
        case "democlean": window.model.clean()
        case "undo": Task { await window.model.undo() }
        case "demodone":
            try? FileManager.default.removeItem(at: SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-demo"))
            log.notice("clean: тестовые папки убраны")
        default: log.notice("clean: неизвестная команда \(arg, privacy: .public)")
        }
    }

    /// Своя папка в ~/Library/Caches: проверка путей, в Корзину, возврат, уборка за собой.
    private func selftest(log: Logger) {
        Task.detached {
            let fm = FileManager.default
            let dir = SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-selftest")
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
            let blob = Data(repeating: 7, count: 3 * 1024 * 1024)
            try? blob.write(to: dir.appendingPathComponent("a.bin"))
            try? blob.write(to: dir.appendingPathComponent("sub/b.bin"))
            // Ссылка наружу: должна уйти как ссылка, цель — остаться.
            let outside = SafePaths.home.appendingPathComponent(".mmp-cleaner-selftest-target")
            try? "keep".write(to: outside, atomically: true, encoding: .utf8)
            try? fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)

            var lines: [String] = []
            lines.append("size \(Bytes.text(Sizer.size(of: dir)))")
            for bad in ["/", NSHomeDirectory(), NSHomeDirectory() + "/Library/Caches", NSHomeDirectory() + "/Documents/x",
                        NSHomeDirectory() + "/Library/Caches/../Preferences", dir.path + "/link/.."] {
                lines.append("refuse \(bad.replacingOccurrences(of: NSHomeDirectory(), with: "~")): \(SafePaths.allowed(URL(fileURLWithPath: bad)) ? "ПРОПУЩЕН!" : "ok")")
            }
            let item = CleanItem(category: .caches, title: "selftest", reason: "", safety: .safe,
                                 urls: [dir.appendingPathComponent("a.bin"), dir.appendingPathComponent("sub"), dir.appendingPathComponent("link")])
            let out = TrashMover.trash([item])
            lines.append("trash moved \(out.moved.count) failed \(out.failed.count) freed \(Bytes.text(out.freed))")
            lines.append("target kept \(fm.fileExists(atPath: outside.path))")
            lines.append("in trash \(out.moved.allSatisfy { fm.fileExists(atPath: SafePaths.expand($0.trashed)) }) journal-short \(out.moved.allSatisfy { $0.original.hasPrefix("~/") })")
            let back = TrashMover.restore(CleanRecord(date: Date(), entries: out.moved, undone: false))
            lines.append("restore \(back.moved.count) failed \(back.failed.count); a.bin \(fm.fileExists(atPath: dir.appendingPathComponent("a.bin").path)) sub/b.bin \(fm.fileExists(atPath: dir.appendingPathComponent("sub/b.bin").path))")
            try? fm.removeItem(at: dir)
            try? fm.removeItem(at: outside)
            for l in lines { log.notice("clean selftest: \(l, privacy: .public)") }
        }
    }
}

struct CleanerSettings: View {
    let open: () -> Void
    @State private var hidden = CleanerModel.excluded.count

    var body: some View {
        let tint = ModuleColor.cleaner.color
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel("Очистка")
            Card {
                Row("Очистка места", subtitle: "Dev-мусор и кеши. Всё уходит в Корзину, прошлую очистку можно отменить") {
                    IconTile("bubbles.and.sparkles", color: tint, size: 24)
                } trailing: {
                    Button("Открыть") { open() }.buttonStyle(.secondary)
                }
                if hidden > 0 {
                    Row("Скрытые строки", subtitle: "Их больше не показывает поиск: \(hidden)") {
                        IconTile("eye.slash", color: tint, size: 24)
                    } trailing: {
                        Button("Вернуть все") { CleanerModel.excluded = []; hidden = 0 }.buttonStyle(.secondary)
                    }
                }
            }
        }
    }
}
