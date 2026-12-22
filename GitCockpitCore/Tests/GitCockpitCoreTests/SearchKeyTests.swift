import Testing
@testable import GitCockpitCore

@Suite("Search key")
struct SearchKeyTests {
    @Test("Case, accents, spaces and punctuation don't matter", arguments: [
        "Git Cockpit", "git-cockpit", "GIT_COCKPIT", "gitcockpit", "cockpít"
    ])
    func matches(query: String) {
        #expect(SearchKey.matches("Git-Cockpit", query: query))
    }

    @Test("A query of punctuation only is matched as typed, an empty one matches nothing")
    func punctuation() {
        #expect(SearchKey.matches("100 %", query: "%"))
        #expect(!SearchKey.matches("100", query: "%"))
        #expect(!SearchKey.matches("anything", query: "  "))
    }

    @Test("Prefixes use the same folding; an empty prefix fits everything")
    func prefix() {
        #expect(SearchKey.hasPrefix("My-App", query: "my a"))
        #expect(!SearchKey.hasPrefix("My-App", query: "app"))
        #expect(SearchKey.hasPrefix("My-App", query: ""))
    }
}
