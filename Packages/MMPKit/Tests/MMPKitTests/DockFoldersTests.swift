import Foundation
import Testing
@testable import Dock

@Suite("Dock folders") @MainActor
struct DockFoldersTests {
    private func defaults(_ values: [String: Any]) -> UserDefaults {
        let name = "mmp.tests.dock.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for (k, v) in values { d.set(v, forKey: k) }
        return d
    }

    /// root/{b.txt, a10.txt, a2.txt, .hidden, Zed/, Tool.app/, x.part}
    private func makeTree() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mmp-dock-\(UUID().uuidString)")
        for d in ["Zed/Inner", "Tool.app/Contents"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        for f in ["b.txt", "a10.txt", "a2.txt", ".hidden", "x.part"] {
            try Data("1".utf8).write(to: root.appendingPathComponent(f))
        }
        return root
    }

    @Test("Separate Dock folders become places of the one explorer, a saved choice wins")
    func migratesFolders() {
        #expect(DockModel.savedExplorer(defaults([:])))
        #expect(DockModel.savedPlaces(defaults([:])) == DockModel.standardPlaces)
        #expect(!DockModel.savedExplorer(defaults(["module.dock.downloads": false])))
        #expect(!DockModel.savedExplorer(defaults(["module.dock.folders": [String]()])))
        let old = defaults(["module.dock.folders": [DockModel.downloadsPath, "/tmp/work"]])
        #expect(DockModel.savedExplorer(old))
        #expect(DockModel.savedPlaces(old) == DockModel.standardPlaces + ["/tmp/work"])
        let new = defaults(["module.dock.folders": ["/tmp/work"], "module.dock.explorer": false, "module.dock.places": ["/tmp"]])
        #expect(!DockModel.savedExplorer(new))
        #expect(DockModel.savedPlaces(new) == ["/tmp"])
    }

    @Test("Folders come first, names sort like Finder, apps are not folders, hidden files are skipped")
    func listsByName() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, status) = FolderListing.read(root, order: .name)
        #expect(status == .ready)
        #expect(files.first?.url.lastPathComponent == "Zed")
        #expect(files.filter(\.isFolder).map(\.url.lastPathComponent) == ["Zed"])
        #expect(files.dropFirst().map(\.url.lastPathComponent).filter { $0.hasSuffix(".txt") } == ["a2.txt", "a10.txt", "b.txt"])
        #expect(!files.contains { $0.url.lastPathComponent == ".hidden" })
        #expect(files.contains { $0.url.lastPathComponent == "x.part" })
        // В «Загрузках» недокачанное показано отдельно.
        #expect(!FolderListing.read(root, order: .added).0.contains { $0.url.lastPathComponent == "x.part" })
    }

    @Test("A folder that is gone is reported as missing, not empty")
    func reportsMissing() {
        #expect(FolderListing.read(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), order: .name).1 == .missing)
    }

    @Test("Explorer goes in, back, up and across, and remembers where it stopped")
    func navigates() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let b = FolderBrowser(start: root)
        defer { b.close() }
        var last: URL?
        b.onMove = { last = $0 }
        let first = b.current
        let zed = root.appendingPathComponent("Zed"), inner = zed.appendingPathComponent("Inner")
        b.go(to: zed)
        b.go(to: zed)
        #expect(b.steps.count == 2)
        b.go(to: inner)
        #expect(b.current.url == inner && last == inner)
        b.up()
        #expect(b.current.url.lastPathComponent == "Zed")
        // В одну папку пришли дважды — шаги разные.
        #expect(Set(b.steps.map(\.id)).count == b.steps.count)
        b.back()
        #expect(b.current.url == inner)
        b.back()
        b.back()
        #expect(b.current === first && !b.canGoBack && last == root)
        b.back()
        #expect(b.steps.count == 1)
        // Выше той папки, с которой начали, — тоже можно.
        b.up()
        #expect(b.current.url.standardizedFileURL.path == root.standardizedFileURL.deletingLastPathComponent().path)
    }

    @Test("The path starts at home, or at the disk root outside of it")
    func trails() {
        func names(_ p: String) -> [String] { FolderBrowser.trail(to: URL(fileURLWithPath: p), home: "/Users/me").map(\.path) }
        #expect(names("/Users/me/Desktop/Work") == ["/Users/me", "/Users/me/Desktop", "/Users/me/Desktop/Work"])
        #expect(names("/Users/me") == ["/Users/me"])
        #expect(names("/Volumes/Disk") == ["/", "/Volumes", "/Volumes/Disk"])
        #expect(names("/") == ["/"])
    }
}

@Suite("System Dock restore") @MainActor
struct SystemDockRestoreTests {
    @Test("Our own hiding delay is never taken for the user's setting")
    func dropsOurDelay() {
        #expect(SystemDock.Saved(autohide: true, delay: 1000).withoutOurDelay.delay == nil)
        #expect(SystemDock.Saved(autohide: true, delay: 0.5).withoutOurDelay.delay == 0.5)
        #expect(SystemDock.Saved(autohide: false, delay: nil).withoutOurDelay.autohide == false)
    }
}
