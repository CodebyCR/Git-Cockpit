//
//  GitRepoHandler.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 22.10.23.
//

import Foundation
import GitCockpitCore

enum GitRepoHandler {
    /// Finds all git repositories below the search paths (see `RepositoryScanner` for what is skipped).
    static func getGitRepositories(from searchPaths: [SearchPathModel]) -> [RepositoryModel] {
        var roots = Set<String>()
        for searchPath in searchPaths {
            roots.formUnion(RepositoryScanner.repositoryRoots(below: URL(fileURLWithPath: searchPath.path)))
        }
        return roots
            .compactMap(RepositoryModel.init(from:))
            .sorted { $0.getName().localizedStandardCompare($1.getName()) == .orderedAscending }
    }
}
