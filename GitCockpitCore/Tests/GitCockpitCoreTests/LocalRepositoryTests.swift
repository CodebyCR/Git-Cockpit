import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Local repositories")
struct LocalRepositoryTests {
    let store: CockpitStore
    let root: URL

    init() throws {
        store = try CockpitStore.inMemory()
        let folder = FileManager.default.temporaryDirectory.appending(path: "gitcockpit-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: CockpitStore.canonicalPath(folder.path))
    }

    /// Creates a fake clone (just `.git/config`) with the given origin.
    @discardableResult
    private func makeRepository(_ relativePath: String, origin: String?) throws -> String {
        let url = root.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.appending(path: ".git"), withIntermediateDirectories: true)
        var config = "[core]\n\tbare = false\n"
        if let origin { config += "[remote \"origin\"]\n\turl = \(origin)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n" }
        try config.write(to: url.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        return url.path
    }

    @Test func directoryExistsFollowsSymlinksLikeFileExists() throws {
        let fileManager = FileManager.default
        let folder = root.appending(path: "folder")
        let file = root.appending(path: "file.txt")
        let link = root.appending(path: "link-to-folder")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: file, atomically: true, encoding: .utf8)
        try fileManager.createSymbolicLink(at: link, withDestinationURL: folder)

        #expect(fileManager.directoryExists(atPath: folder.path))
        #expect(fileManager.directoryExists(atPath: link.path))
        #expect(!fileManager.directoryExists(atPath: file.path))
        #expect(!fileManager.directoryExists(atPath: root.appending(path: "missing").path))
    }

    @Test(arguments: [
        ("https://github.com/Owner/Repo.git", "github.com/owner/repo"),
        ("git@github.com:owner/repo.git", "github.com/owner/repo"),
        ("ssh://git@github.com:22/owner/repo", "github.com/owner/repo"),
        ("https://user:token@gitlab.com/group/sub/repo/", "gitlab.com/group/sub/repo")
    ])
    func normalizesRemotes(remote: String, expected: String) {
        #expect(GitRemote.normalizedKey(remote) == expected)
    }

    @Test func parsesGitHubNamesAndCloneURLs() {
        #expect(GitRemote.gitHubFullName("git@github.com:CodebyCR/Git-Cockpit.git") == "codebycr/git-cockpit")
        #expect(GitRemote.gitHubFullName("https://gitlab.com/a/b") == nil)
        #expect(GitRemote.cloneURL(for: "owner/repo") == "https://github.com/owner/repo.git")
        #expect(GitRemote.cloneURL(for: "git@github.com:owner/repo.git") == "git@github.com:owner/repo.git")
    }

    @Test func scannerSkipsDependencyCheckouts() throws {
        try makeRepository("App", origin: "https://github.com/me/app.git")
        try makeRepository("App-abcdefghijklmnopqrstuvwxyzab/SourcePackages/checkouts/swift-nio", origin: nil)
        try makeRepository("web/node_modules/left-pad", origin: nil)
        try makeRepository("Nested/Tool", origin: nil)

        let names = RepositoryScanner.repositoryRoots(below: root).map { URL(fileURLWithPath: $0).lastPathComponent }
        #expect(names.sorted() == ["App", "Tool"])
    }

    @Test func addingAFolderRegistersEveryRepository() throws {
        try makeRepository("one", origin: "git@github.com:me/one.git")
        try makeRepository("two", origin: nil)

        let result = try store.addLocalRepositories(at: root.path)
        #expect(result.addedSearchPath == root.path)
        #expect(result.repositories.map(\.name).sorted() == ["one", "two"])
        #expect(result.repositories.first { $0.name == "one" }?.githubFullName == "me/one")

        // A repository inside an existing location does not become a location of its own.
        let again = try store.addLocalRepositories(at: root.appending(path: "one").path)
        #expect(again.addedSearchPath == nil)
        #expect(try store.searchPaths().count == 1)
    }

    @Test func addingSomethingWithoutRepositoriesFails() throws {
        #expect(throws: CockpitError.self) { try store.addLocalRepositories(at: root.path) }
        #expect(throws: CockpitError.self) { try store.addLocalRepositories(at: root.appending(path: "missing").path) }
    }

    @Test func findsClonesOfTheSameUpstream() throws {
        let first = try makeRepository("a/app", origin: "https://github.com/me/app.git")
        let second = try makeRepository("b/app", origin: "git@github.com:me/app.git")
        let gitlabA = try makeRepository("c/lib", origin: "https://gitlab.com/team/lib.git")
        let gitlabB = try makeRepository("d/lib", origin: "git@gitlab.com:team/lib.git")
        try makeRepository("e/solo", origin: "https://github.com/me/solo.git")
        _ = try store.addLocalRepositories(at: root.path)

        let groups = try store.duplicateGroups()
        #expect(groups.map(\.upstream) == ["gitlab.com/team/lib", "me/app"])
        #expect(groups[1].projects.compactMap(\.localPath) == [first, second])
        #expect(groups[0].projects.compactMap(\.localPath) == [gitlabA, gitlabB])

        let reports = try DuplicateReport.make(store: store, includeGitState: false)
        #expect(reports.count == 2)
        #expect(reports.allSatisfy { $0.diverged == nil && $0.clones.count == 2 })
    }

    @Test func searchCoversProjectsCardsAndNotes() throws {
        let project = try store.upsertRepository(name: "Coffee-Kit", localPath: "/c", githubFullName: "me/coffee-kit")
        let other = try store.upsertRepository(name: "Other", localPath: "/o", githubFullName: nil)
        try store.addCard(repositoryID: other.id, title: "Brew more coffee")
        try store.addCard(repositoryID: other.id, title: "Unrelated", body: "100% done")
        try store.setNotes("Ideas: COFFEE grinder", forRepository: other.id)

        let results = try store.search("coffee")
        #expect(results.projects.map(\.id) == [project.id])
        #expect(results.cards.map(\.title) == ["Brew more coffee"])
        #expect(results.notes.map(\.id) == [other.id])
        // LIKE wildcards in the query are matched literally.
        #expect(try store.search("100%").cards.map(\.title) == ["Unrelated"])
        #expect(try store.search("   ").isEmpty)
    }

    @Test func searchIgnoresSpacesAndPunctuation() throws {
        let project = try store.upsertRepository(name: "Git-Cockpit", localPath: "/g", githubFullName: "me/git_cockpit")
        try store.addCard(repositoryID: project.id, title: "Café-Menü bauen")
        let tag = try store.createTag(name: "Swift UI", red: 0, green: 0, blue: 1)
        try store.setTags([tag.id], forRepository: project.id)

        #expect(try store.search("Git Cockpit").projects.map(\.id) == [project.id])
        #expect(try store.search("gitcockpit").projects.map(\.id) == [project.id])
        #expect(try store.search("cafe menu").cards.map(\.title) == ["Café-Menü bauen"])
        #expect(try store.search("#swiftui").tags.map(\.name) == ["Swift UI"])

        #expect(SearchKey.make("Git-Cockpit (Café)") == "gitcockpitcafe")
        #expect(SearchKey.matches("Git-Cockpit", query: "git cockpit"))
        #expect(!SearchKey.matches("Git-Cockpit", query: "cockpits"))
        #expect(SearchKey.matches("100% done", query: "%"))
    }

    @Test func searchFindsProjectsByTag() throws {
        let app = try store.upsertRepository(name: "App", localPath: "/a", githubFullName: nil)
        let lib = try store.upsertRepository(name: "Lib", localPath: "/l", githubFullName: nil)
        let swiftUI = try store.createTag(name: "SwiftUI", red: 0.2, green: 0.4, blue: 0.9)
        let client = try store.createTag(name: "Client X", red: 0.9, green: 0.3, blue: 0.2)
        try store.setTags([swiftUI.id], forRepository: app.id)
        try store.setTags([client.id], forRepository: lib.id)

        // Free text matches tag names, and the tagged projects come along.
        let free = try store.search("swiftui")
        #expect(free.tags.map(\.name) == ["SwiftUI"])
        #expect(free.projects.map(\.id) == [app.id])

        // `#` searches tags only, by prefix: "#cli" finds "Client X", not "App".
        let tagged = try store.search("#cli")
        #expect(tagged.tags.map(\.name) == ["Client X"])
        #expect(tagged.projects.map(\.id) == [lib.id])
        #expect(try store.search("#").isEmpty)
    }

    @Test func tagsCanBeRenamedAndRecoloredButStayUnique() throws {
        let tag = try store.createTag(name: "Swift", red: 1, green: 0.5, blue: 0)
        try store.createTag(name: "Rust", red: 0.6, green: 0.3, blue: 0.1)

        let renamed = try store.updateTag(id: tag.id, name: "Swift 6", red: 0, green: 0.5, blue: 1)
        #expect(try store.tags().first { $0.id == tag.id } == renamed)
        #expect(throws: CockpitError.self) { try store.updateTag(id: tag.id, name: "rust", red: 0, green: 0, blue: 0) }
        #expect(throws: CockpitError.self) { try store.updateTag(id: 999, name: "Ghost", red: 0, green: 0, blue: 0) }
    }

    @Test func movingARepositoryKeepsItsProject() throws {
        let path = try makeRepository("old/app", origin: "https://github.com/me/app.git")
        _ = try store.addLocalRepositories(at: root.appending(path: "old").path)
        let project = try #require(try store.repository(localPath: path))
        try store.addCard(repositoryID: project.id, title: "Keep me")
        try store.setNotes("Notes stay", forRepository: project.id)
        let target = root.appending(path: "new")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let result = try store.moveLocalRepository(at: path, into: target.path)

        #expect(result.newPath == target.appending(path: "app").path)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(FileManager.default.fileExists(atPath: result.newPath + "/.git/config"))
        let moved = try #require(try store.repository(localPath: result.newPath))
        #expect(moved.id == project.id)
        #expect(moved.notes == "Notes stay")
        #expect(try store.cards(repositoryID: moved.id).map(\.title) == ["Keep me"])
        #expect(try store.repository(localPath: path) == nil)
        // "new" is not covered by the old location, so the repository becomes one.
        #expect(result.addedSearchPath == result.newPath)
        #expect(Set(try store.searchPaths().map(\.path)) == [root.appending(path: "old").path, result.newPath])
    }

    @Test func renamingARepositoryKeepsItsProjectAndRereadsTheRemote() throws {
        let path = try makeRepository("Code/OldName", origin: "https://github.com/me/old-name.git")
        let parent = root.appending(path: "Code").path
        _ = try store.addLocalRepositories(at: parent)
        let project = try #require(try store.repository(localPath: path))
        try store.addCard(repositoryID: project.id, title: "Keep me")
        // The remote was renamed on GitHub as well.
        try """
            [remote "origin"]
            \turl = https://github.com/me/NewName.git
            """.write(toFile: path + "/.git/config", atomically: true, encoding: .utf8)

        let result = try store.moveLocalRepository(at: path, into: parent, name: "NewName")

        #expect(result.newPath == root.appending(path: "Code/NewName").path)
        #expect(!FileManager.default.fileExists(atPath: path))
        let renamed = try #require(try store.repository(localPath: result.newPath))
        #expect(renamed.id == project.id)
        #expect(renamed.name == "NewName")
        #expect(renamed.githubFullName?.lowercased() == "me/newname")
        #expect(try store.cards(repositoryID: renamed.id).map(\.title) == ["Keep me"])
        // The parent location still covers the renamed clone.
        #expect(result.addedSearchPath == nil)
    }

    @Test func renamingRefusesInvalidNames() throws {
        let path = try makeRepository("app", origin: nil)
        for name in ["", "  ", "a/b", ".", ".."] {
            #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: path, into: root.path, name: name) }
        }
        #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: path, into: root.path, name: "app") }
        #expect(FileManager.default.fileExists(atPath: path + "/.git/config"))
    }

    @Test func movingReplacesALocationThatWasTheRepositoryItself() throws {
        let path = try makeRepository("solo", origin: nil)
        _ = try store.addLocalRepositories(at: path)
        #expect(try store.searchPaths().map(\.path) == [path])
        let target = root.appending(path: "Projects")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try store.addSearchPath(target.path)

        let result = try store.moveLocalRepository(at: path, into: target.path)

        #expect(result.addedSearchPath == nil)
        #expect(try store.searchPaths().map(\.path) == [target.path])
    }

    @Test func movingRefusesInvalidTargets() throws {
        let path = try makeRepository("app", origin: nil)
        try makeRepository("taken/app", origin: nil)
        let taken = root.appending(path: "taken").path

        #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: path, into: taken) }
        #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: path, into: path + "/.git") }
        #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: path, into: root.path) }
        #expect(throws: CockpitError.self) { try store.moveLocalRepository(at: taken, into: root.appending(path: "missing").path) }
        #expect(FileManager.default.fileExists(atPath: path + "/.git/config"))
    }

    @Test func nestedTransactionsRollBackIndependently() throws {
        try store.database.transaction {
            try store.addSearchPath("/kept")
            _ = try? store.database.transaction {
                try store.addSearchPath("/discarded")
                throw CockpitError.invalidInput("rollback")
            }
        }
        #expect(try store.searchPaths().map(\.path) == ["/kept"])
    }
}
