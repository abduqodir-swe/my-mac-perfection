import Foundation
import Testing
@testable import MacFixes

@Suite("Layout fix") @MainActor
struct LayoutFixTests {
    @Test("The last word before the caret, with the spaces after it")
    func lastWord() {
        #expect(LayoutFix.lastWord("ghbdtn") == "ghbdtn")
        #expect(LayoutFix.lastWord("hello ghbdtn") == "ghbdtn")
        #expect(LayoutFix.lastWord("hello ghbdtn  ") == "ghbdtn  ")
        #expect(LayoutFix.lastWord("one\nghbdtn") == "ghbdtn")
        #expect(LayoutFix.lastWord("ghbdtn\n") == "")
        #expect(LayoutFix.lastWord("   ") == "")
        #expect(LayoutFix.lastWord("") == "")
    }

    @Test("Shift taps count only when quick, and start over after a pause or a reset")
    func taps() {
        let t0 = Date(timeIntervalSince1970: 0)
        var s = ShiftTaps()
        #expect([0, 0.2, 0.4].map { s.tap(at: t0 + $0) } == [1, 2, 3])
        #expect(s.tap(at: t0 + 1.0) == 1)
        #expect(s.tap(at: t0 + 1.2) == 2)
        s.reset()
        #expect(s.tap(at: t0 + 1.3) == 1)
    }

    @Test("In a line only the words typed in the wrong layout change")
    func line() {
        let map: [Character: String] = ["g": "п", "h": "р", "b": "и", "d": "в", "t": "е", "n": "т", ",": "б"]
        func fix(_ s: String) -> String { LayoutFix.retype(s, foreign: ["g", "h", "b", "d", "t", "n"]) { map[$0] } }
        #expect(fix("ghbdtn привет") == "привет привет")
        #expect(fix("да, ghbdtn  ") == "да, привет  ")
        #expect(fix("привет") == "привет")
        #expect(fix("") == "")
    }

    @Test("One word is already fixed by the double Shift")
    func severalWords() {
        #expect(!LayoutFix.hasSeveralWords([false, false]))
        #expect(!LayoutFix.hasSeveralWords([true, false, false, true]))
        #expect(LayoutFix.hasSeveralWords([false, true, false]))
        #expect(!LayoutFix.hasSeveralWords([]))
    }
}
