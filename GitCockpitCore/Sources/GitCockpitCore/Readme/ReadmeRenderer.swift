//
//  ReadmeRenderer.swift
//  GitCockpitCore
//
//  README Markdown → HTML with cmark-gfm (the parser GitHub uses): tables, task lists, autolinks,
//  footnotes and raw HTML. `document(…)` wraps it in a page with styles, highlight.js and a strict
//  Content-Security-Policy, so scripts from a README never run.
//

import Foundation
import cmark_gfm
import cmark_gfm_extensions

public enum ReadmeRenderer {
    /// URL scheme the app serves repository files under, so relative images resolve.
    public static let assetScheme = "readme-asset"

    /// The HTML body for `markdown`. Raw HTML is kept; `tagfilter` neutralizes `<script>`, `<iframe>`,
    /// `<style>` and friends, like on GitHub.
    public static func html(fromMarkdown markdown: String) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        let options = CMARK_OPT_UNSAFE | CMARK_OPT_FOOTNOTES
        guard let parser = unsafe cmark_parser_new(options) else { return "" }
        defer { unsafe cmark_parser_free(parser) }

        for name in ["table", "strikethrough", "autolink", "tagfilter", "tasklist"] {
            if let extensionPointer = unsafe cmark_find_syntax_extension(name) {
                unsafe cmark_parser_attach_syntax_extension(parser, extensionPointer)
            }
        }
        unsafe cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = unsafe cmark_parser_finish(parser) else { return "" }
        defer { unsafe cmark_node_free(document) }

        guard let rendered = unsafe cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else {
            return ""
        }
        defer { unsafe free(rendered) }
        return unsafe String(cString: rendered)
    }

    /// A complete page for a WKWebView. Only the inline scripts carrying this page's nonce may run,
    /// which also blocks event-handler attributes (`onerror=` …) inside the README.
    public static func document(markdown: String) -> String {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let policy = [
            "default-src 'none'",
            "img-src https: http: data: \(assetScheme):",
            "media-src https: \(assetScheme):",
            "style-src 'unsafe-inline'",
            "script-src 'nonce-\(nonce)'"
        ].joined(separator: "; ")

        return """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>\(resource("github.min", "css"))</style>
            <style>@media (prefers-color-scheme: dark) { \(resource("github-dark.min", "css")) }</style>
            <style>\(resource("readme", "css"))</style>
            </head>
            <body>
            <article>
            \(html(fromMarkdown: markdown))
            </article>
            <script nonce="\(nonce)">\(resource("highlight.min", "js"))</script>
            <script nonce="\(nonce)">\(resource("readme", "js"))</script>
            </body>
            </html>
            """
    }

    private static func resource(_ name: String, _ fileExtension: String) -> String {
        guard let url = resourceBundle?.url(forResource: name, withExtension: fileExtension, subdirectory: "Resources"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }

    /// The package's resource bundle. Deliberately not `Bundle.module`: its generated accessor
    /// calls `fatalError` when the bundle is not where it expects it (seen in Xcode debug builds
    /// with the debug dylib), which took the whole app down when the README inspector opened.
    /// A missing bundle now only costs the styling.
    private static let resourceBundle: Bundle? = {
        let bundleName = "GitCockpitCore_GitCockpitCore.bundle"
        let ownBundle = Bundle(for: BundleFinder.self)
        let candidates: [URL?] = [
            Bundle.main.resourceURL,                                // App: Contents/Resources
            ownBundle.resourceURL,                                  // Framework / test bundle
            Bundle.main.bundleURL,                                  // CLI / MCP: next to the binary
            Bundle.main.executableURL?.deletingLastPathComponent(),
            ownBundle.bundleURL.deletingLastPathComponent()         // `swift test`: next to the .xctest
        ]
        for case let directory? in candidates {
            if let bundle = Bundle(url: directory.appendingPathComponent(bundleName)) {
                return bundle
            }
        }
        return nil
    }()

    private final class BundleFinder {}
}
