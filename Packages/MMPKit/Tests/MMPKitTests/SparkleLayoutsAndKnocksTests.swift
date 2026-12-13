import CoreGraphics
import Foundation
import Testing
@testable import Cleaner
@testable import Input
@testable import Windows

@Suite("Sparkle, Layouts & KnockDetector")
struct SparkleLayoutsAndKnocksTests {
    @Test("Sparkle XML parser skips deltas and selects the full enclosure")
    func sparkleSkipsDeltas() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:version>10</sparkle:version>
              <sparkle:shortVersionString>1.2.0</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
              <enclosure url="https://example.com/App-1.2.0.dmg" sparkle:edSignature="FULLSIG" length="1234567" type="application/octet-stream"/>
              <sparkle:deltas>
                <enclosure url="https://example.com/App-1.2.0-from-1.1.delta" sparkle:deltaFrom="9" sparkle:edSignature="DELTASIG" length="1000"/>
              </sparkle:deltas>
            </item>
          </channel>
        </rss>
        """
        let items = Sparkle.parse(Data(xml.utf8))
        #expect(items.count == 1)
        #expect(items[0].version == "10")
        #expect(items[0].short == "1.2.0")
        #expect(items[0].url?.absoluteString == "https://example.com/App-1.2.0.dmg")
        #expect(items[0].signature == "FULLSIG")
        #expect(items[0].length == 1_234_567)
    }

    @Test("Version comparison orders numeric segments properly")
    func versionCompare() {
        #expect(Sparkle.compare("1.10", "1.9") == .orderedDescending)
        #expect(Sparkle.compare("2.0", "2") == .orderedSame)
        #expect(Sparkle.compare("15.0", "15.4.1") == .orderedAscending)
    }

    @Test("WindowLayout computes accurate rects inside visibleFrame")
    func layoutMath() {
        let screen = CGRect(x: 100, y: 25, width: 1200, height: 800)
        let current = CGRect(x: 200, y: 100, width: 500, height: 400)

        #expect(WindowLayout.leftHalf.rect(in: screen, current: current) == CGRect(x: 100, y: 25, width: 600, height: 800))
        #expect(WindowLayout.rightHalf.rect(in: screen, current: current) == CGRect(x: 700, y: 25, width: 600, height: 800))
        #expect(WindowLayout.maximize.rect(in: screen, current: current) == screen)

        let oversized = CGRect(x: 0, y: 0, width: 2000, height: 1500)
        let centered = WindowLayout.center.rect(in: screen, current: oversized)
        #expect(centered == screen)

        let leftTwoThirds = WindowLayout.leftTwoThirds.rect(in: screen, current: current)
        #expect(abs(leftTwoThirds.width - 800) < 0.01)
    }

    @Test("KnockDetector recognizes 2 taps and rejects 4 taps")
    func knockDetection() {
        let det = KnockDetector()
        det.threshold = 0.25
        var gestures: [Int] = []
        var rejected: [Int] = []
        det.onGesture = { gestures.append($0) }
        det.onRejected = { rejected.append($0) }

        var t = 10.0
        func calm(_ seconds: Double) {
            let steps = Int(seconds / 0.005)
            for _ in 0..<steps {
                t += 0.005
                det.feed(.init(x: 0, y: 0, z: 1.0), at: t)
            }
        }
        func tap(_ strength: Double = 0.7) {
            t += 0.005
            det.feed(.init(x: 0, y: 0, z: 1.0 + strength), at: t)
            calm(0.22)
        }

        // Разогрев фона.
        calm(0.5)
        // Двойной стук → жест 2.
        tap(); tap()
        calm(0.7)
        #expect(gestures == [2])
        #expect(rejected.isEmpty)

        // Четыре стука → отброшен (тряска).
        tap(); tap(); tap(); tap()
        calm(0.7)
        #expect(gestures == [2])
        #expect(rejected == [4])
    }
}
