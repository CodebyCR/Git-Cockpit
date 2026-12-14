//
//  GitCockpitTests.swift
//  Git CockpitTests
//
//  Created by Christoph Rohde on 28.05.23.
//

import Foundation
@testable import Git_Cockpit
import Testing

/// A throwaway repository on disk: `.git/config` and `.git/HEAD`, removed again by `delete()`.
struct TemporaryRepository {
    let root: URL

    init(name: String = "Sample Repo", remote: String? = nil, head: String = "ref: refs/heads/main") throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "GitCockpitTests-\(UUID().uuidString)")
            .appending(path: name)
        let git = root.appending(path: ".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)

        var config = "[core]\n    repositoryformatversion = 0\n"
        if let remote {
            config += "[remote \"origin\"]\n    url = \(remote)\n"
        }
        try config.write(to: git.appending(path: "config"), atomically: true, encoding: .utf8)
        try (head + "\n").write(to: git.appending(path: "HEAD"), atomically: true, encoding: .utf8)
    }

    var model: RepositoryModel? { RepositoryModel(from: root.path) }

    func delete() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }
}

@Suite("Repository model")
struct RepositoryModelSuite {
    @Test("Reads name, branch and the GitHub remote from disk")
    func readsRepository() throws {
        let repository = try TemporaryRepository(remote: "git@github.com:CodebyCR/Git-Cockpit.git")
        defer { repository.delete() }

        let model = try #require(repository.model)
        #expect(model.displayName == "Sample Repo")
        #expect(model.currentBranch == "main")
        #expect(model.gitHubFullName == "codebycr/git-cockpit")
        #expect(model.remoteHost == "github.com")
        #expect(model.remoteWebURL?.absoluteString == "https://github.com/codebycr/git-cockpit")
        #expect(model.lastModified != nil)
    }

    @Test("A repository without remote has no host, GitHub name or web URL")
    func withoutRemote() throws {
        let repository = try TemporaryRepository()
        defer { repository.delete() }

        let model = try #require(repository.model)
        #expect(model.remote == nil)
        #expect(model.remoteHost == nil)
        #expect(model.gitHubFullName == nil)
        #expect(model.remoteWebURL == nil)
    }

    @Test("Other hosts keep their host name and HTTPS remotes open in the browser")
    func otherHost() throws {
        let repository = try TemporaryRepository(remote: "https://gitlab.com/team/tool.git")
        defer { repository.delete() }

        let model = try #require(repository.model)
        #expect(model.gitHubFullName == nil)
        #expect(model.remoteHost == "gitlab.com")
        #expect(model.remoteWebURL?.absoluteString == "https://gitlab.com/team/tool.git")
    }

    @Test("A folder without .git/config is not a repository")
    func notARepository() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GitCockpitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(RepositoryModel(from: folder.path) == nil)
    }
}

@Suite("Clone groups")
struct RepositoryGroupSuite {
    @Test("Clones of the same upstream form one group, newest clone first")
    func groupsClones() throws {
        let older = try TemporaryRepository(name: "Tool", remote: "https://github.com/team/tool.git")
        let newer = try TemporaryRepository(name: "Tool copy", remote: "git@github.com:team/tool.git")
        let other = try TemporaryRepository(name: "Other")
        defer { [older, newer, other].forEach { $0.delete() } }

        // Make the second clone the most recently touched one.
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-3_600)],
            ofItemAtPath: older.root.appending(path: ".git").path
        )

        let models = try [older, newer, other].map { try #require($0.model) }
        let groups = RepositoryGroup.make(from: models)

        #expect(groups.count == 2)
        let tool = try #require(groups.first { $0.hasDuplicates })
        #expect(tool.clones.count == 2)
        #expect(tool.primary.displayName == "Tool copy")
        #expect(tool.upstream == "team/tool")
        #expect(groups.contains { !$0.hasDuplicates && $0.primary.displayName == "Other" })
    }
}

@Suite("Tag colors")
struct TagColorSuite {
    @Test("Chip text reaches 4.5:1 contrast for every palette color", arguments: TagPalette.colors)
    func readableText(color: ColorComponents) {
        for background in [ColorComponents.white, .darkSurface] {
            let text = color.readable(on: background)
            #expect(text.contrast(with: background) >= 4.5)
        }
    }

    @Test("Contrast ratio of black on white is 21:1")
    func contrastRange() {
        #expect(abs(ColorComponents.black.contrast(with: .white) - 21) < 0.01)
        #expect(ColorComponents.white.contrast(with: .white) == 1)
    }
}
