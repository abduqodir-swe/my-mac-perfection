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

    @Test("The old Downloads switch becomes the folder list, a saved list wins")
    func migratesDownloadsSwitch() {
        #expect(DockModel.savedFolders(defaults([:])) == [DockModel.downloadsPath])
        #expect(DockModel.savedFolders(defaults(["module.dock.downloads": false])) == [])
        #expect(DockModel.savedFolders(defaults(["module.dock.downloads": true, "module.dock.folders": ["/tmp"]])) == ["/tmp"])
        #expect(DockModel.savedFolders(defaults(["module.dock.folders": [String]()])) == [])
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

    @Test("Moving a folder keeps the others in order and ignores places outside the list")
    func reorders() {
        #expect(DockModel.moved("a", to: 2, in: ["a", "b", "c"]) == ["b", "c", "a"])
        #expect(DockModel.moved("c", to: 0, in: ["a", "b", "c"]) == ["c", "a", "b"])
        #expect(DockModel.moved("b", to: 1, in: ["a", "b", "c"]) == nil)
        #expect(DockModel.moved("a", to: 3, in: ["a", "b", "c"]) == nil)
        #expect(DockModel.moved("x", to: 0, in: ["a"]) == nil)
    }

    @Test("Going into folders and back keeps the visited ones and never leaves the root")
    func navigates() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let b = FolderBrowser(root: root)
        defer { b.close() }
        let first = b.current
        let zed = root.appendingPathComponent("Zed"), inner = zed.appendingPathComponent("Inner")
        b.enter(zed)
        b.enter(zed)
        #expect(b.stack.count == 2)
        b.enter(inner)
        #expect(b.current.url == inner)
        b.back()
        #expect(b.current.url == zed)
        b.enter(inner)
        b.go(to: 0)
        #expect(b.current === first)
        b.back()
        #expect(b.stack.count == 1 && !b.canGoBack)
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
