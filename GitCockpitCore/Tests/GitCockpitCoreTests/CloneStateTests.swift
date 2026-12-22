import Foundation
import Testing
@testable import GitCockpitCore

/// Real clones of a real (local) upstream: what git says about them, and whether Git Cockpit
/// calls one safe to delete. A wrong "safe" loses somebody's work.
@Suite("Clone state")
final class CloneStateTests {
    private let root: URL
    private var upstream: String { root.appending(path: "upstream.git").path }

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "clones-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: CockpitStore.canonicalPath(folder.path))

        git(root.path, "init", "-q", "--bare", "-b", "main", upstream)
        let seed = root.appending(path: "seed").path
        git(root.path, "clone", "-q", upstream, seed)
        git(seed, "switch", "-q", "-C", "main")
        commit(seed, "README.md")
        git(seed, "push", "-q", "-u", "origin", "main")
        try FileManager.default.removeItem(atPath: seed)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func git(_ path: String, _ arguments: String...) -> String {
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        let outcome = Git(path: path).runReportingErrors(identity + arguments)
        #expect(outcome.succeeded, "git \(arguments.joined(separator: " ")): \(outcome.output)")
        return outcome.output
    }

    private func commit(_ path: String, _ file: String) {
        FileManager.default.createFile(atPath: path + "/" + file, contents: Data(file.utf8))
        git(path, "add", file)
        git(path, "commit", "-q", "-m", "add \(file)")
    }

    private func clone(_ name: String) -> String {
        let path = root.appending(path: name).path
        git(root.path, "clone", "-q", upstream, path)
        return path
    }

    /// The report for two clones; the first has a card, so it is the one to keep.
    private func report(_ keep: String, _ other: String) throws -> (keep: DuplicateReport.Clone, other: DuplicateReport.Clone) {
        let store = try CockpitStore.inMemory()
        let kept = try store.upsertRepository(name: "keep", localPath: keep, githubFullName: "me/app")
        try store.upsertRepository(name: "other", localPath: other, githubFullName: "me/app")
        try store.addCard(repositoryID: kept.id, title: "Card", status: .todo)

        let report = try #require(try DuplicateReport.make(store: store).first)
        #expect(report.recommendedKeep == kept.id)
        return (
            try #require(report.clones.first { $0.localPath == keep }),
            try #require(report.clones.first { $0.localPath == other })
        )
    }

    @Test("Status: branch, commit, ahead/behind and changed files")
    func readsStatus() {
        let path = clone("a")
        #expect(GitStatus.read(at: path).isClean)

        commit(path, "local.txt")
        FileManager.default.createFile(atPath: path + "/untracked.txt", contents: nil)
        let status = GitStatus.read(at: path)
        #expect(status.branch == "main")
        #expect(status.upstream == "origin/main")
        #expect(status.lastCommitSubject == "add local.txt")
        #expect(status.ahead == 1)
        #expect(status.behind == 0)
        #expect(status.uncommittedChanges == 1)
        #expect(!status.isClean)

        git(path, "switch", "-q", "--detach")
        #expect(GitStatus.read(at: path).branch == nil)
    }

    @Test("A folder without a repository has no branch and no commit")
    func readsNoRepository() {
        let status = GitStatus.read(at: root.appending(path: "missing").path)
        #expect(status.branch == nil)
        #expect(status.head == nil)
    }

    @Test("An untouched second clone is safe to remove, the recommended one never is")
    func untouchedClone() throws {
        let (keep, other) = try report(clone("a"), clone("b"))
        #expect(other.safeToRemove == true)
        #expect(other.blockers.isEmpty)
        #expect(keep.safeToRemove == false)
    }

    enum LocalWork: CaseIterable {
        case uncommitted, unpushed, branchWithoutRemote, unpushedOnOtherBranch, remoteBranchDeleted, stash, detached
    }

    @Test("Any work that exists only in the clone blocks its removal", arguments: LocalWork.allCases)
    func localWork(_ work: LocalWork) throws {
        let keep = clone("a")
        let other = clone("b")
        switch work {
        case .uncommitted:
            FileManager.default.createFile(atPath: other + "/new.txt", contents: nil)
        case .unpushed:
            commit(other, "new.txt")
        case .branchWithoutRemote:
            git(other, "branch", "idea")
        case .unpushedOnOtherBranch:
            git(other, "switch", "-q", "-c", "idea")
            git(other, "push", "-q", "-u", "origin", "idea")
            commit(other, "new.txt")
            git(other, "switch", "-q", "main")
        case .remoteBranchDeleted:
            git(other, "switch", "-q", "-c", "idea")
            git(other, "push", "-q", "-u", "origin", "idea")
            commit(other, "new.txt")
            git(other, "switch", "-q", "main")
            git(other, "push", "-q", "origin", "--delete", "idea")
        case .stash:
            try Data("changed".utf8).write(to: URL(fileURLWithPath: other + "/README.md"))
            git(other, "stash")
        case .detached:
            git(other, "switch", "-q", "--detach")
        }
        let clone = try report(keep, other).other
        #expect(clone.safeToRemove == false)
        #expect(!clone.blockers.isEmpty)
    }

    @Test("Activity counts own commits only, and automatic tags follow it")
    func activity() async throws {
        let path = clone("a")
        git(path, "config", "user.email", "test@example.com")
        commit(path, "mine.txt")
        git(path, "-c", "user.email=other@example.com", "commit", "-q", "--allow-empty", "--author=Other <other@example.com>", "-m", "theirs")

        let activity = RepositoryActivity.read(at: path)
        #expect(activity.ownCommitsThisWeek == 2)  // the upstream's first commit and mine.txt
        #expect(activity.lastCommit != nil)

        let store = try CockpitStore.inMemory()
        let project = try store.upsertRepository(name: "app", localPath: path, githubFullName: nil)
        #expect(try await store.refreshAutoTags())
        #expect(try await store.refreshAutoTags() == false)
        let latest = try #require(try store.tags().first { $0.autoTag == .latest })
        #expect(try store.repositoryTagIDs()[project.id]?.contains(latest.id) == true)
    }
}
