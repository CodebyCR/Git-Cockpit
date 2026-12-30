import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Removing projects and moving locations")
final class RemoveProjectTests {
    let root: String
    let store: CockpitStore
    /// What a test moved to the Trash.
    private var trashed: [String] = []

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remove-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "code"), withIntermediateDirectories: true)
        root = CockpitStore.canonicalPath(folder.path)
        store = try CockpitStore.inMemory()
    }

    deinit { for path in [root] + trashed { try? FileManager.default.removeItem(atPath: path) } }

    private func git(_ path: String, _ arguments: String...) {
        let result = Git(path: path).runReportingErrors(["-c", "user.name=t", "-c", "user.email=t@example.com"] + arguments)
        #expect(result.succeeded, "\(result.output)")
    }

    /// A clone in `code`, pushed to a remote unless `pushed` is false.
    private func clone(_ name: String, pushed: Bool = true) throws -> RepositoryWrapper {
        let path = root + "/code/" + name
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        git(path, "init", "-q", "-b", "main")
        git(path, "commit", "-q", "--allow-empty", "-m", "first")
        if pushed {
            let remote = root + "/remote-" + name
            try FileManager.default.createDirectory(atPath: remote, withIntermediateDirectories: true)
            git(remote, "init", "-q", "--bare")
            git(path, "remote", "add", "origin", remote)
            git(path, "push", "-q", "-u", "origin", "main")
        }
        return try store.registerLocalRepository(at: path)
    }

    /// What the app does after every scan.
    private func rescan() async throws {
        let ignored = Set(try store.ignoredPaths().map(\.path))
        let roots = try store.searchPaths().flatMap {
            RepositoryScanner.repositoryRoots(below: URL(fileURLWithPath: $0.path), skipping: ignored)
        }
        try await store.syncLocalRepositories(roots.map {
            LocalRepositoryRecord(name: URL(fileURLWithPath: $0).lastPathComponent, localPath: $0, githubFullName: nil)
        })
    }

    @Test func aKeptFolderIsIgnoredUntilAskedFor() async throws {
        try store.addLocation(at: root + "/code")
        let app = try clone("App", pushed: false)
        let path = try #require(app.localPath)
        #expect(try store.removeProject(id: app.id, files: .keep).ignoredPath == path)
        #expect(FileManager.default.fileExists(atPath: path))

        try await rescan()
        #expect(try store.repositories().isEmpty)
        // A scan that started before the removal still reports the clone.
        try await store.syncLocalRepositories([LocalRepositoryRecord(name: "App", localPath: path, githubFullName: nil)])
        #expect(try store.repositories().isEmpty)

        try store.unignorePath(path)
        try await rescan()
        #expect(try store.repositories().map(\.localPath) == [path])
        #expect(throws: CockpitError.self) { try store.unignorePath(path) }
    }

    @Test func addingAnIgnoredCloneByNameBringsItBack() throws {
        try store.addLocation(at: root + "/code")
        _ = try clone("Other")
        let app = try clone("App")
        try store.removeProject(id: app.id, files: .keep)
        #expect(try store.addLocalRepositories(at: root + "/code").repositories.map(\.name) == ["Other"])
        #expect(try store.addLocalRepositories(at: root + "/code/App").repositories.map(\.name) == ["App"])
        #expect(try store.ignoredPaths().isEmpty)
    }

    @Test func contentNeedsForce() throws {
        let app = try clone("App")
        try store.addCard(repositoryID: app.id, title: "Card")
        try store.setNotes("note", forRepository: app.id)
        #expect(try store.removalCheck(projectID: app.id).content == ["1 card(s)", "project notes"])
        #expect(throws: CockpitError.self) { try store.removeProject(id: app.id, files: .keep) }
        try store.removeProject(id: app.id, files: .keep, force: true)
        #expect(try store.repositories().isEmpty)
    }

    @Test func trashingKeepsUnsavedWorkUnlessForced() throws {
        let clean = try clone("Clean")
        #expect(try store.removalCheck(projectID: clean.id).folderBlockers.isEmpty)
        trashed.append(try #require(try store.removeProject(id: clean.id, files: .trash).trashPath))
        #expect(!FileManager.default.fileExists(atPath: root + "/code/Clean"))
        #expect(try store.ignoredPaths().isEmpty)

        let dirty = try clone("Dirty")
        try "x".write(toFile: root + "/code/Dirty/file", atomically: true, encoding: .utf8)
        #expect(throws: CockpitError.self) { try store.removeProject(id: dirty.id, files: .trash) }
        #expect(FileManager.default.fileExists(atPath: root + "/code/Dirty"))
        #expect(try store.repository(id: dirty.id) != nil)

        let unpushed = try clone("Unpushed", pushed: false)
        #expect(throws: CockpitError.self) { try store.removeProject(id: unpushed.id, files: .trash) }
        trashed.append(try #require(try store.removeProject(id: unpushed.id, files: .trash, force: true).trashPath))
    }

    @Test func aMissingFolderIsNotIgnored() throws {
        let gone = try store.upsertRepository(name: "Gone", localPath: root + "/code/Gone", githubFullName: nil)
        #expect(try store.removalCheck(projectID: gone.id).folder == .missing)
        try store.removeProject(id: gone.id, files: .trash)
        let remote = try store.upsertRepository(name: "Remote", localPath: nil, githubFullName: "me/remote")
        try store.removeProject(id: remote.id, files: .keep)
        #expect(try store.repositories().isEmpty && store.ignoredPaths().isEmpty)
    }

    @Test func movingAnIgnoredCloneKeepsItIgnored() throws {
        try store.addLocation(at: root + "/code")
        let app = try clone("App")
        try store.removeProject(id: app.id, files: .keep)
        try FileManager.default.createDirectory(atPath: root + "/code/new", withIntermediateDirectories: true)
        let result = try store.moveLocalRepository(at: root + "/code/App", into: root + "/code/new")
        #expect(result.repository == nil)
        #expect(try store.ignoredPaths().map(\.path) == [root + "/code/new/App"])
        #expect(try store.repositories().isEmpty)
    }

    @Test func movesALocationWithItsProjects() throws {
        let app = try clone("App")
        let hidden = try clone("Hidden")
        let location = try store.addLocation(at: root + "/code")
        #expect(location.projectCount == 2 && location.exists)
        try store.removeProject(id: hidden.id, files: .keep)
        try store.addCard(repositoryID: app.id, title: "Card")
        // Left over from an earlier move to the same place.
        try store.upsertRepository(name: "App", localPath: root + "/new/work/App", githubFullName: nil)
        try FileManager.default.createDirectory(atPath: root + "/new", withIntermediateDirectories: true)

        let result = try store.moveLocation(id: location.id, into: root + "/new", name: "work")
        #expect(result.movedProjects == 1 && result.newPath == root + "/new/work")
        #expect(try store.repositories().map(\.localPath) == [root + "/new/work/App"])
        #expect(try store.cards(repositoryID: app.id).count == 1)
        #expect(try store.ignoredPaths().map(\.path) == [root + "/new/work/Hidden"])
        #expect(try store.locations().map(\.path) == [root + "/new/work"])
        #expect(FileManager.default.fileExists(atPath: root + "/new/work/App/.git"))

        #expect(throws: CockpitError.self) { try store.moveLocation(id: location.id, into: root + "/new/work/App") }
        #expect(throws: CockpitError.self) { try store.moveLocation(id: location.id, into: root + "/new") }
    }

    @Test func tools() async throws {
        let connection = try await MCPTestConnection(store: store)
        let gone = try store.upsertRepository(name: "Gone", localPath: root + "/code/Gone", githubFullName: nil)
        try store.addCard(repositoryID: gone.id, title: "Card")
        #expect(try await connection.callTool("list_projects", "{}").text.contains(#""missing" : true"#))
        #expect(try await connection.callTool("remove_project", #"{"project":"Gone"}"#).isError)
        #expect(try await connection.callTool("remove_project", #"{"project":"Gone","files":"keep"}"#).text.contains("1 card(s)"))
        #expect(try await !connection.callTool("remove_project", #"{"project":"Gone","files":"keep","force":true}"#).isError)

        _ = try clone("App")
        let added = try await connection.callTool("add_location", #"{"path":"\#(root)/code"}"#)
        #expect(added.text.contains(#""project_count" : 1"#), "\(added.text)")
        try FileManager.default.createDirectory(atPath: root + "/new", withIntermediateDirectories: true)
        let id = try #require(try store.locations().first?.id)
        #expect(try await !connection.callTool("move_location", #"{"location":"\#(id)","folder":"\#(root)/new"}"#).isError)
        #expect(try await !connection.callTool("remove_project", #"{"project":"App","files":"keep"}"#).isError)
        #expect(try await connection.callTool("list_ignored_paths", "{}").text.contains("new/code/App"))
        #expect(try await !connection.callTool("unignore_path", #"{"path":"\#(root)/new/code/App"}"#).isError)
        #expect(try await !connection.callTool("remove_location", #"{"location":"\#(root)/new/code"}"#).isError)
        #expect(try store.locations().isEmpty)
        await connection.close()
    }
}
