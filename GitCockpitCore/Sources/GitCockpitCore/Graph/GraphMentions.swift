//
//  GraphMentions.swift
//  GitCockpitCore
//
//  Finds the projects and cards a text names, for the `mentions` edges of the project graph:
//  GitHub URLs and owner/repo, issue URLs, `#123` and "Karte 123" / "card 123", and project names.
//

import Foundation

/// Something a text names.
public struct GraphMention: Hashable, Sendable {
    public enum Target: Hashable, Sendable {
        case repository(Int64)
        case card(Int64)
    }

    public var target: Target
    /// The text that matched, e.g. `#179` or `CodebyCR/Project-Info`.
    public var evidence: String
}

/// Lookup tables for finding mentions; build once per graph.
struct MentionIndex {
    /// Where a text comes from: a card's title and body, or a project's notes.
    enum Source {
        case card(Card)
        case repository(Int64)

        var repositoryID: Int64 {
            switch self {
            case .card(let card): card.repositoryID
            case .repository(let id): id
            }
        }
    }

    /// card id → its project.
    private let cardProjects: [Int64: Int64]
    /// `owner/repo#number` (lowercased) → card linked to that issue.
    private let issueCards: [String: Int64]
    /// project id → issue number → card linked to that issue.
    private let issueNumbers: [Int64: [Int: Int64]]
    /// owner/repo (lowercased) → the project that stands for it.
    private let fullNames: [String: Int64]
    /// Project names as patterns, longest first.
    private let names: [(id: Int64, pattern: NSRegularExpression)]

    // GitHub URL, optionally to an issue or pull request.
    private static let url = regex(
        #"https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:/(?:issues|pull)/([0-9]+))?(?=[^A-Za-z0-9_.-]|$)"#
    )
    // owner/repo, not inside a path or URL.
    private static let fullName = regex(
        #"(?<![A-Za-z0-9_.\-/:@])([A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9_.-]*[A-Za-z0-9_])(?![A-Za-z0-9_\-/])"#
    )
    // "Karte 123", "card #123"
    private static let cardWord = regex(#"(?i)\b(?:karte|card)\s*#?\s*([0-9]+)\b"#)
    // "#123", not part of a URL fragment or an HTML entity
    private static let hashNumber = regex(#"(?<![A-Za-z0-9_&/#])#([0-9]+)\b"#)

    init(repositories: [RepositoryWrapper], cards: [Card]) {
        cardProjects = Dictionary(cards.map { ($0.id, $0.repositoryID) }, uniquingKeysWith: { first, _ in first })
        var issueCards: [String: Int64] = [:]
        var issueNumbers: [Int64: [Int: Int64]] = [:]
        for card in cards {
            if let number = card.issueNumber { issueNumbers[card.repositoryID, default: [:]][number] = card.id }
            guard let url = card.issueURL?.absoluteString,
                  let match = Self.url.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
                  let owner = Self.group(match, 1, url), let repo = Self.group(match, 2, url),
                  let number = Self.group(match, 3, url)
            else { continue }
            issueCards["\(owner)/\(repo)#\(number)".lowercased()] = card.id
        }
        self.issueCards = issueCards
        self.issueNumbers = issueNumbers
        fullNames = Self.canonicalProjects(repositories)
        names = repositories
            // Shorter names ("CLI", "App") are ordinary words far too often.
            .filter { $0.name.count >= 4 && $0.name.contains(where: \.isLetter) }
            .sorted { $0.name.count > $1.name.count }
            .compactMap { project in Self.namePattern(project.name).map { (project.id, $0) } }
    }

    /// The projects and cards `text` names, without the source itself, each target once.
    func mentions(in text: String, from source: Source) -> [GraphMention] {
        var found: [GraphMention] = []
        var seen = Set<GraphMention.Target>()
        func add(_ target: GraphMention.Target, _ evidence: String) {
            switch (target, source) {
            case (.card(let id), .card(let card)) where id == card.id: return
            case (.repository(let id), _) where id == source.repositoryID: return
            default: break
            }
            if seen.insert(target).inserted { found.append(GraphMention(target: target, evidence: evidence)) }
        }
        let range = NSRange(text.startIndex..., in: text)

        for match in Self.url.matches(in: text, range: range) {
            guard let owner = Self.group(match, 1, text), let repo = Self.group(match, 2, text),
                  let whole = Self.group(match, 0, text) else { continue }
            if let number = Self.group(match, 3, text), let card = issueCards["\(owner)/\(repo)#\(number)".lowercased()] {
                add(.card(card), whole)
            } else if let project = fullNames["\(owner)/\(repo)".lowercased()] {
                add(.repository(project), whole)
            }
        }
        for match in Self.fullName.matches(in: text, range: range) {
            guard let name = Self.group(match, 1, text), let project = fullNames[name.lowercased()] else { continue }
            add(.repository(project), name)
        }
        for match in Self.cardWord.matches(in: text, range: range) {
            guard let digits = Self.group(match, 1, text), let id = Int64(digits), cardProjects[id] != nil,
                  let whole = Self.group(match, 0, text) else { continue }
            add(.card(id), whole)
        }
        for match in Self.hashNumber.matches(in: text, range: range) {
            guard let digits = Self.group(match, 1, text), let number = Int64(digits),
                  let whole = Self.group(match, 0, text) else { continue }
            // #12 stays inside the project: first the card of issue 12, as on GitHub, then card 12 if it
            // belongs to the same project. In other projects' texts the number is usually a PR, a build or
            // an issue of another tracker; "card 12" links across projects.
            let project = source.repositoryID
            if let id = issueNumbers[project]?[Int(number)] {
                add(.card(id), whole)
            } else if case .card(let card) = source, card.hasIssue {
                continue
            } else if cardProjects[number] == project {
                add(.card(number), whole)
            }
        }
        // Longest names first; a shorter name inside a longer one ("Sudoku" in "Pixel Sudoku") does not count.
        var claimed: [NSRange] = []
        for (id, pattern) in names {
            let free = pattern.matches(in: text, range: range).filter { match in
                !claimed.contains { NSIntersectionRange($0, match.range).length > 0 }
            }
            claimed += free.map(\.range)
            if let match = free.first, let whole = Self.group(match, 0, text) {
                add(.repository(id), whole)
            }
        }
        return found
    }

    /// owner/repo (lowercased) → one project. Clones of the same repository are separate projects;
    /// the one with a local clone, then the oldest, stands for all of them.
    static func canonicalProjects(_ repositories: [RepositoryWrapper]) -> [String: Int64] {
        var result: [String: RepositoryWrapper] = [:]
        for project in repositories {
            guard let fullName = project.githubFullName?.lowercased() else { continue }
            if let current = result[fullName] {
                let better = project.localPath != nil && current.localPath == nil
                    || (project.localPath != nil) == (current.localPath != nil) && project.id < current.id
                if better { result[fullName] = project }
            } else {
                result[fullName] = project
            }
        }
        return result.mapValues(\.id)
    }

    /// The name as a whole word, case-sensitive; `-`, `_` and spaces between its parts are
    /// interchangeable or may be left out ("Git-Cockpit", "Git Cockpit", "GitCockpit"). Not as part of
    /// a path or of owner/repo (`CodebyCR/…`): those are matched as full names.
    private static func namePattern(_ name: String) -> NSRegularExpression? {
        let parts = name.split(whereSeparator: { "-_ ".contains($0) }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty else { return nil }
        let body = parts.joined(separator: "[-_ ]?")
        return try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-/.])"# + body + #"(?![A-Za-z0-9_\-/])"#)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, _ text: String) -> String? {
        guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return nil }
        return String(text[range])
    }
}
