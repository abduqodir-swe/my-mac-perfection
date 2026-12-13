import Foundation
import Testing
@testable import Cleaner
@testable import Core

@Suite("SafePaths & Diagnostics")
struct SafePathsAndDiagnosticsTests {
    @Test("Sensitive path fragments are always denied")
    func deniedFragments() {
        #expect(SafePaths.denied("/Library/Caches/com.1password.app"))
        #expect(SafePaths.denied("/Library/Caches/KeychainSync"))
        #expect(SafePaths.denied("/Library/Caches/com.apple.iCloudHelper"))
        #expect(SafePaths.denied("/Library/Caches/huggingface/hub"))
        #expect(SafePaths.denied("/Library/Caches/CrowdStrikeFalcon"))
        #expect(!SafePaths.denied("/Library/Caches/com.example.demo"))
    }

    @Test("Path shortening and expansion round-trip")
    func shortAndExpand() {
        let full = SafePaths.home.appendingPathComponent("Library/Caches/demo").path
        let short = SafePaths.short(full)
        #expect(short == "~/Library/Caches/demo")
        #expect(SafePaths.expand(short) == full)
        #expect(SafePaths.short("/tmp/other") == "/tmp/other")
    }

    @Test("SafePaths.check refuses traversal, system paths, roots, and own bundles")
    func checkRefusals() {
        #expect(!SafePaths.allowed(URL(fileURLWithPath: "/System/Library/Caches")))
        #expect(!SafePaths.allowed(URL(fileURLWithPath: "/etc/hosts")))
        #expect(!SafePaths.allowed(URL(string: "https://example.com/file")!))

        let cachesRoot = SafePaths.home.appendingPathComponent("Library/Caches")
        #expect(!SafePaths.allowed(cachesRoot))

        let traversal = cachesRoot.appendingPathComponent("foo/../../Desktop")
        #expect(!SafePaths.allowed(traversal))

        let own = cachesRoot.appendingPathComponent("com.mymacperfection.app")
        #expect(!SafePaths.allowed(own))
    }

    @Test("IPS crash log summarizer extracts exception and faulting frames")
    func summarizeIPS() {
        let ips = """
        {"app_name":"My Mac Perfection","bundleID":"com.mymacperfection.app","timestamp":"2026-12-12 10:00:00"}
        {
          "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS"},
          "termination": {"indicator": "Namespace SIGNAL", "reasons": ["Terminating Process: exc handler"]},
          "faultingThread": 0,
          "usedImages": [{"name": "My Mac Perfection"}, {"name": "AppKit"}],
          "threads": [{
            "frames": [
              {"imageIndex": 0, "symbol": "IslandModel.update()", "symbolLocation": 42},
              {"imageIndex": 1, "symbol": "NSApplicationMain", "symbolLocation": 12}
            ]
          }]
        }
        """
        let summary = Diagnostics.summarizeIPS(ips)
        #expect(summary.contains("EXC_BAD_ACCESS"))
        #expect(summary.contains("SIGSEGV"))
        #expect(summary.contains("Namespace SIGNAL"))
        #expect(summary.contains("IslandModel.update() + 42"))
        #expect(summary.contains("AppKit: NSApplicationMain + 12"))
    }
}
