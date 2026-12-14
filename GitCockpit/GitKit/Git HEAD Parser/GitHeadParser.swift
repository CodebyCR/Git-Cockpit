//
//  GitHeadParser.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 18.11.23.
//

import Foundation

nonisolated enum GitHeadError: Error {
    case undefinedRepoPath
    case fileReadError(String)
    case unreadableBranchName
    case unparsable

    var localizedDescription: String {
        switch self {
        case .undefinedRepoPath:
            return "Undefined repository path."
        case .fileReadError(let details):
            return "Error reading file at: \(details)"
        case .unreadableBranchName:
            return "Error unreadable branch name."
        case .unparsable:
            return "HEAD file can't be parsed"
        }
    }
}

nonisolated struct GitHeadParser {
    let repoRootPath: URL

    init(withRepositoryRoot path: URL) {
        self.repoRootPath = path
    }

    /// The checked-out branch (e.g. `feature/login`), or the short commit hash for a detached HEAD.
    func getCurrentBranch() -> Result<String, GitHeadError> {
        let headURL = repoRootPath.appending(path: ".git/HEAD")

        guard let headContent = try? String(contentsOf: headURL, encoding: .utf8) else {
            return .failure(.fileReadError(headURL.path))
        }

        let head = headContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let refPrefix = "ref: refs/heads/"

        if head.hasPrefix(refPrefix) {
            let branch = String(head.dropFirst(refPrefix.count))
            return branch.isEmpty ? .failure(.unreadableBranchName) : .success(branch)
        }
        if head.count >= 7, head.allSatisfy(\.isHexDigit) {
            return .success(String(head.prefix(7)))
        }
        return .failure(.unparsable)
    }
}
