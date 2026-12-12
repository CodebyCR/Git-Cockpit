import Foundation

/// Helpers for `origin` remote URLs (https, ssh and scp-like `git@host:owner/repo.git`).
public enum GitRemote {
    /// URL of the `origin` remote from `<repository>/.git/config`.
    public static func originURL(ofRepositoryAt path: String) -> String? {
        let configPath = URL(fileURLWithPath: path).appending(path: ".git/config").path
        guard let config = try? String(contentsOfFile: configPath, encoding: .utf8) else { return nil }

        var inOrigin = false
        for rawLine in config.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line.replacingOccurrences(of: " ", with: "") == #"[remote"origin"]"#
            } else if inOrigin, line.hasPrefix("url") {
                let parts = line.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { return parts[1].trimmingCharacters(in: .whitespaces) }
            }
        }
        return nil
    }

    /// Host and path in lower case without scheme, user and `.git`, e.g. `github.com/owner/repo`.
    /// Two clones with the same key share the same upstream.
    public static func normalizedKey(_ remote: String) -> String? {
        var text = remote.trimmingCharacters(in: .whitespaces).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let at = text.firstIndex(of: "@"), !text[..<at].contains("/") { text = String(text[text.index(after: at)...]) }
        // scp-like syntax uses ':' between host and path; drop a port-less colon.
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") {
            let afterColon = text[text.index(after: colon)...]
            let port = afterColon.prefix { $0.isNumber }
            text = String(text[..<colon]) + "/" + afterColon.dropFirst(port.count).drop { $0 == "/" }
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        return text.contains("/") ? text : nil
    }

    /// `owner/repo` (lower case) for GitHub remotes.
    public static func gitHubFullName(_ remote: String) -> String? {
        guard let key = normalizedKey(remote), key.hasPrefix("github.com/") else { return nil }
        let path = key.dropFirst("github.com/".count)
        return path.split(separator: "/").count == 2 ? String(path) : nil
    }

    /// Clone URL for `owner/repo` shorthands; full URLs are returned unchanged.
    public static func cloneURL(for reference: String) -> String {
        let parts = reference.split(separator: "/")
        let isShorthand = parts.count == 2 && !reference.contains(":") && !reference.hasPrefix(".") && !reference.hasPrefix("/")
        return isShorthand ? "https://github.com/\(reference).git" : reference
    }
}
