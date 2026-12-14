//
//  RepositoryGroup.swift
//  Git Cockpit
//

import Foundation
import GitCockpitCore

/// All local clones of one upstream repository. Clones without a remote stay on their own.
nonisolated struct RepositoryGroup: Identifiable, Hashable {
    /// Most recently updated clone first.
    let clones: [RepositoryModel]
    let upstream: String?

    var primary: RepositoryModel { clones[0] }
    var id: String { primary.id }
    var hasDuplicates: Bool { clones.count > 1 }

    func contains(_ id: RepositoryModel.ID?) -> Bool {
        clones.contains { $0.id == id }
    }

    /// Groups clones that share an `origin` (same GitHub repo or same normalized remote URL).
    /// The order of the first clone of every group in `repositories` is kept.
    static func make(from repositories: [RepositoryModel]) -> [RepositoryGroup] {
        var order: [String] = []
        var members: [String: [RepositoryModel]] = [:]
        for repository in repositories {
            let key = repository.upstreamKey ?? "path:" + repository.pathToRoot
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(repository)
        }
        return order.map { key in
            let clones = members[key]!.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
            return RepositoryGroup(clones: clones, upstream: key.hasPrefix("path:") ? nil : key)
        }
    }
}

nonisolated extension RepositoryModel {
    /// Identifies the upstream: `owner/repo` for GitHub, otherwise `host/path` of the remote.
    var upstreamKey: String? {
        gitHubFullName ?? remote.flatMap { GitRemote.normalizedKey($0.absoluteString) }
    }
}
