//
//  ReadmeWebView.swift
//  Git Cockpit
//
//  Shows a README rendered by GitCockpitCore.ReadmeRenderer: HTML, GitHub alerts, highlighted code.
//  Grows to its content height so the surrounding inspector scrolls, not the web view.
//

import AppKit
import GitCockpitCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ReadmeWebView: View {
    let markdown: String
    /// Folder the README lives in; relative images and links resolve against it.
    let baseDirectory: URL

    @State private var height: CGFloat = 120

    var body: some View {
        ReadmeWebViewRepresentable(markdown: markdown, baseDirectory: baseDirectory, height: $height)
            .frame(height: height)
            .animation(nil, value: height)
    }
}

// MARK: - AppKit bridge

private struct ReadmeWebViewRepresentable: NSViewRepresentable {
    let markdown: String
    let baseDirectory: URL
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(height: $height)
    }

    func makeNSView(context: Context) -> PassthroughWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(context.coordinator.assets, forURLScheme: ReadmeRenderer.assetScheme)
        let messages = WeakMessageHandler(context.coordinator)
        configuration.userContentController.add(messages, name: "height")
        configuration.userContentController.add(messages, name: "copy")

        let webView = PassthroughWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")  // transparent: the inspector material shows through
        webView.allowsMagnification = false
        context.coordinator.load(markdown: markdown, baseDirectory: baseDirectory, into: webView)
        return webView
    }

    func updateNSView(_ webView: PassthroughWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.load(markdown: markdown, baseDirectory: baseDirectory, into: webView)
    }

    static func dismantleNSView(_ webView: PassthroughWebView, coordinator: Coordinator) {
        // The page may still post a height after SwiftUI tore the view down (switching repositories,
        // closing the inspector). Writing that into the freed @State crashed inside the attribute graph
        // during a scroll view commit, so the coordinator ignores everything from here on.
        coordinator.isActive = false
        coordinator.pendingHeight?.cancel()
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        let assets = RepositoryAssetHandler()
        private var loaded: (markdown: String, base: URL)?
        /// False once the view is dismantled; late messages from the page are dropped.
        var isActive = true
        /// The last reported height waits for the next main-actor turn, so it never lands in the
        /// middle of a SwiftUI update or scroll commit, and a burst of reports causes one update.
        var pendingHeight: Task<Void, Never>?

        init(height: Binding<CGFloat>) {
            self.height = height
        }

        /// Reloads only when the README or its folder changed (SwiftUI calls update often).
        func load(markdown: String, baseDirectory: URL, into webView: WKWebView) {
            if let loaded, loaded.markdown == markdown, loaded.base == baseDirectory { return }
            loaded = (markdown, baseDirectory)
            assets.root = baseDirectory.standardizedFileURL
            webView.loadHTMLString(
                ReadmeRenderer.document(markdown: markdown),
                baseURL: URL(string: "\(ReadmeRenderer.assetScheme)://repository/")
            )
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "height":
                guard isActive, let value = message.body as? Double, value.isFinite, value > 0 else { return }
                let newHeight = CGFloat(value.rounded(.up))
                pendingHeight?.cancel()
                pendingHeight = Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self, self.isActive, !Task.isCancelled else { return }
                    if abs(self.height.wrappedValue - newHeight) > 0.5 { self.height.wrappedValue = newHeight }
                }
            case "copy":
                guard isActive, let text = message.body as? String else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard action.navigationType == .linkActivated, let url = action.request.url else {
                decisionHandler(.allow)
                return
            }
            // Anchors within the README scroll in place; everything else opens outside.
            if url.scheme == ReadmeRenderer.assetScheme, url.fragment != nil, url.path == "/" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if url.scheme == ReadmeRenderer.assetScheme {
                if let file = assets.fileURL(for: url) { NSWorkspace.shared.open(file) }
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

/// Avoids the retain cycle WKUserContentController creates with its handlers.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Serves files of the repository under `readme-asset://repository/…` (images, videos, linked files).
/// Paths that leave the repository folder are refused.
@MainActor
final class RepositoryAssetHandler: NSObject, WKURLSchemeHandler {
    var root = URL(fileURLWithPath: "/nonexistent")

    func fileURL(for url: URL) -> URL? {
        let relative = (url.path.removingPercentEncoding ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let file = root.appending(path: relative).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/") else { return nil }
        return file
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = fileURL(for: url), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mimeType = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Vertical scrolling goes to the inspector around it; horizontal scrolling stays here (wide code blocks).
final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            // `nextResponder` is `unowned(unsafe)` in AppKit; the responder chain outlives this event.
            unsafe nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
