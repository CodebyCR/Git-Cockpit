//
//  GitRepoHandler.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 22.10.23.
//

import Foundation
import GitCockpitCore

nonisolated enum GitRepoHandler {
    /// Finds all git repositories below the search paths (see `RepositoryScanner` for what is skipped).
    /// `@concurrent`: walks the folders on the concurrent pool, never on the caller's (main) actor.
    @concurrent
    static func getGitRepositories(from searchPaths: [SearchPathModel], skipping ignored: Set<String>) async -> [RepositoryModel] {
        var roots = Set<String>()
        for searchPath in searchPaths {
            roots.formUnion(RepositoryScanner.repositoryRoots(below: URL(fileURLWithPath: searchPath.path), skipping: ignored))
        }
        return roots
            .compactMap(RepositoryModel.init(from:))
            .sorted { $0.getName().localizedStandardCompare($1.getName()) == .orderedAscending }
    }
}
