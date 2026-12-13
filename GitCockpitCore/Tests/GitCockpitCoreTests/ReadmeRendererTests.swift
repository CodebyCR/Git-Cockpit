import Foundation
import Testing
@testable import GitCockpitCore

@Suite("README rendering")
struct ReadmeRendererTests {
    @Test("GitHub Markdown and raw HTML are rendered, scripts are neutralized")
    func rendersGitHubFlavoredMarkdown() {
        let html = ReadmeRenderer.html(fromMarkdown: """
            <p align="center"><img src="logo.png" width="80"></p>

            | Name | Value |
            | ---- | ----- |
            | a    | 1     |

            - [x] done
            - [ ] open

            ```swift
            let answer = 42
            ```

            <script>alert(1)</script>
            """)

        #expect(html.contains(#"<p align="center"><img src="logo.png" width="80"></p>"#))
        #expect(html.contains("<table>"))
        #expect(html.contains(#"type="checkbox""#))
        #expect(html.contains(#"<code class="language-swift">"#))
        #expect(!html.contains("<script>"))
    }

    @Test("The page only allows its own scripts and ships the highlighter")
    func documentHasPolicyAndResources() throws {
        let page = ReadmeRenderer.document(markdown: "# Title")
        #expect(page.contains("<h1>Title</h1>"))
        let policy = try #require(page.firstMatch(of: /script-src 'nonce-(\w+)'/))
        #expect(page.contains(#"<script nonce="\#(policy.1)">"#))
        #expect(page.contains("Highlight.js v11"))
        #expect(page.contains("--note:"))
    }
}
