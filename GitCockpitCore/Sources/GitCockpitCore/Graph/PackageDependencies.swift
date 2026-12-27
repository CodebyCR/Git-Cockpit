//
//  PackageDependencies.swift
//  GitCockpitCore
//
//  Reads which packages a local clone depends on, for the `depends_on` edges of the project graph:
//  Swift packages from Package.swift, Package.resolved and Xcode projects, in the clone's root
//  and one folder below it.
//

import Foundation

public enum PackageDependencies {
    public struct Reference: Hashable, Sendable {
        public enum Location: Hashable, Sendable {
            /// owner/repo on GitHub.
            case github(String)
            /// A local package, as an absolute standardized path.
            case path(String)
        }

        public var location: Location
        /// The file it came from, relative to the clone, e.g. `GitCockpitCore/Package.swift`.
        public var file: String
    }

    /// The dependencies declared in the clone at `root`, each location once (first file wins).
    public static func references(at root: String) -> [Reference] {
        let fileManager = FileManager.default
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
        var folders = [rootURL]
        if let children = try? fileManager.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) {
            folders += children.filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && !skippedFolders.contains(url.lastPathComponent)
                    && !url.pathExtension.hasPrefix("xc")
            }.sorted { $0.path < $1.path }
        }

        var result: [Reference] = []
        var seen = Set<Reference.Location>()
        func add(_ location: Reference.Location?, _ file: URL) {
            guard let location, seen.insert(location).inserted else { return }
            // Resolved like the root: the directory listing returns /private/tmp where the root is /tmp.
            let path = file.resolvingSymlinksInPath().path
            let relative = path.hasPrefix(rootURL.path + "/") ? String(path.dropFirst(rootURL.path.count + 1)) : path
            result.append(Reference(location: location, file: relative))
        }

        for folder in folders {
            let manifest = folder.appending(path: "Package.swift")
            if let text = try? String(contentsOf: manifest, encoding: .utf8) {
                for url in matches(manifestURL, in: text) { add(githubFullName(url).map { .github($0) }, manifest) }
                for path in matches(manifestPath, in: text) { add(.path(resolve(path, in: folder)), manifest) }
            }
            let resolved = folder.appending(path: "Package.resolved")
            for url in resolvedURLs(resolved) { add(githubFullName(url).map { .github($0) }, resolved) }
        }

        // Xcode projects and workspaces in the root: their resolved packages and package references.
        let xcode = (try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        for container in xcode.sorted(by: { $0.path < $1.path }) {
            switch container.pathExtension {
            case "xcodeproj":
                let resolved = container.appending(path: "project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
                for url in resolvedURLs(resolved) { add(githubFullName(url).map { .github($0) }, resolved) }
                let project = container.appending(path: "project.pbxproj")
                if let text = try? String(contentsOf: project, encoding: .utf8) {
                    for url in matches(pbxRemote, in: text) { add(githubFullName(url).map { .github($0) }, project) }
                    for path in matches(pbxLocal, in: text) { add(.path(resolve(path, in: rootURL)), project) }
                }
            case "xcworkspace":
                let resolved = container.appending(path: "xcshareddata/swiftpm/Package.resolved")
                for url in resolvedURLs(resolved) { add(githubFullName(url).map { .github($0) }, resolved) }
            default:
                break
            }
        }
        return result
    }

    /// owner/repo of a GitHub URL (https, ssh or git@ form), nil for other hosts.
    public static func githubFullName(_ url: String) -> String? {
        let text = url.trimmingCharacters(in: .whitespaces)
        guard let match = githubURL.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let owner = Range(match.range(at: 1), in: text), let repo = Range(match.range(at: 2), in: text)
        else { return nil }
        return "\(text[owner])/\(text[repo])"
    }

    // MARK: Private

    private static let skippedFolders: Set<String> = ["node_modules", "Pods", "Carthage", "DerivedData", "build", "vendor"]

    private static let githubURL = regex(#"github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$"#)
    private static let manifestURL = regex(#"\.package\s*\(\s*(?:name:\s*"[^"]*"\s*,\s*)?url:\s*"([^"]+)""#)
    private static let manifestPath = regex(#"\.package\s*\(\s*(?:name:\s*"[^"]*"\s*,\s*)?path:\s*"([^"]+)""#)
    private static let pbxRemote = regex(#"repositoryURL\s*=\s*"([^"]+)""#)
    private static let pbxLocal = regex(#"relativePath\s*=\s*"?([^";]+)"?\s*;"#)

    /// The package URLs of a Package.resolved file (format 1: object.pins[].repositoryURL; 2 and 3: pins[].location).
    private static func resolvedURLs(_ file: URL) -> [String] {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        let pins = (json["pins"] as? [[String: Any]]) ?? ((json["object"] as? [String: Any])?["pins"] as? [[String: Any]]) ?? []
        return pins.compactMap { ($0["location"] ?? $0["repositoryURL"]) as? String }
    }

    private static func resolve(_ path: String, in folder: URL) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : folder.appending(path: expanded)
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }
}
