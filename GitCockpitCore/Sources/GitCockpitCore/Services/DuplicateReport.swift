import Foundation

/// Clones sharing an upstream, with the working copy state of each clone.
/// Used by `gitcockpit duplicates` and the MCP tool `find_duplicates`.
public struct DuplicateReport: Encodable, Sendable {
    public struct Clone: Encodable, Sendable {
        public var projectID: Int64
        public var name: String
        public var localPath: String
        public var git: GitStatus?
    }

    public var upstream: String
    public var clones: [Clone]
    /// True if the clones are on different commits (or branches).
    public var diverged: Bool?

    /// Reading the git state runs a few `git` commands per clone.
    public static func make(store: CockpitStore, includeGitState: Bool = true) throws -> [DuplicateReport] {
        try store.duplicateGroups().map { group in
            let clones = group.projects.compactMap { project -> Clone? in
                guard let path = project.localPath else { return nil }
                return Clone(
                    projectID: project.id,
                    name: project.name,
                    localPath: path,
                    git: includeGitState ? GitStatus.read(at: path) : nil
                )
            }
            let states = Set(clones.compactMap { $0.git.map { "\($0.branch ?? "")@\($0.head ?? "")" } })
            return DuplicateReport(
                upstream: group.upstream,
                clones: clones,
                diverged: includeGitState ? states.count > 1 : nil
            )
        }
    }
}

/// JSON settings shared by the CLI and the MCP server: snake_case keys, ISO dates.
public enum CockpitJSON {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
