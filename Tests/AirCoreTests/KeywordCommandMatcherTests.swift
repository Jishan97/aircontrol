import AirCore
import Testing

@Suite("KeywordCommandMatcher")
struct KeywordCommandMatcherTests {
    @Test("Matches instant Tier 0 commands")
    func matchesInstantCommands() {
        #expect(KeywordCommandMatcher.match("click")?.action == "click")
        #expect(KeywordCommandMatcher.match("  Double Click! ")?.action == "double_click")
        #expect(KeywordCommandMatcher.match("double-click")?.action == "double_click")
        #expect(KeywordCommandMatcher.match("right click")?.action == "right_click")
        #expect(KeywordCommandMatcher.match("right-click")?.action == "right_click")

        let down = KeywordCommandMatcher.match("scroll down")
        #expect(down?.action == "scroll")
        #expect(down?.direction == "down")

        let up = KeywordCommandMatcher.match("Scroll Up.")
        #expect(up?.action == "scroll")
        #expect(up?.direction == "up")

        let nextApp = KeywordCommandMatcher.match("next app")
        #expect(nextApp?.action == "press_keys")
        #expect(nextApp?.target == "cmd+tab")

        #expect(KeywordCommandMatcher.match("mission control")?.action == "mission_control")
        #expect(KeywordCommandMatcher.match("undo")?.target == "cmd+z")
        #expect(KeywordCommandMatcher.match("copy")?.target == "cmd+c")
        #expect(KeywordCommandMatcher.match("paste")?.target == "cmd+v")

        let openSafari = KeywordCommandMatcher.match("open Safari")
        #expect(openSafari?.action == "open_app")
        #expect(openSafari?.target == "Safari")
    }

    @Test("Contextual commands return nil for Tier 1 AI routing")
    func contextualCommandsReturnNil() {
        #expect(KeywordCommandMatcher.match("close this") == nil)
        #expect(KeywordCommandMatcher.match("move this to the left half") == nil)
        #expect(KeywordCommandMatcher.match("click Save") == nil)
        #expect(KeywordCommandMatcher.match("   ") == nil)
    }
}
