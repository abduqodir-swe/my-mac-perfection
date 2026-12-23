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
}
