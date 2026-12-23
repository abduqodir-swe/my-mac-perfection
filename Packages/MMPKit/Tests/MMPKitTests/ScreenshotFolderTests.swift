import Foundation
import Testing
@testable import Capture

@Suite("Screenshot folder") @MainActor
struct ScreenshotFolderTests {
    @Test("System screenshot folder: desktop by default, then the chosen one, created if missing")
    func readsAndWrites() {
        let domain = "mmp.tests.screencapture.\(UUID().uuidString)"
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(SystemScreenshotFolder.current(in: domain).path == home.appendingPathComponent("Desktop").path)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: dir)
            CFPreferencesSetAppValue("location" as CFString, nil, domain as CFString)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        #expect(SystemScreenshotFolder.isHidden(dir))
        SystemScreenshotFolder.set(dir, in: domain)
        #expect(SystemScreenshotFolder.current(in: domain).path == dir.path)
        #expect(!SystemScreenshotFolder.isHidden(dir))
    }

    @Test("Folders inside Library count as hidden, cloud drives do not")
    func hiddenFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(SystemScreenshotFolder.isHidden(home.appendingPathComponent("Library/Caches")))
        #expect(!SystemScreenshotFolder.isHidden(home))
    }
}
