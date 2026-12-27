import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Merged branches")
struct MergedBranchesTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "merged-\(UUID().uuidString)").path

    /// Runs git in the test repository and fails the test on errors.
    @discardableResult
    func git(_ arguments: String...) -> String {
        run(in: folder, arguments)
    }

    /// Runs git in `directory` and fails the test on errors.
    @discardableResult
    func run(in directory: String, _ arguments: [String]) -> String {
        let outcome = Git(path: directory).runReportingErrors(
            ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
        )
        #expect(outcome.succeeded, "git \(arguments.joined(separator: " ")): \(outcome.output)")
        return outcome.output
    }

    func commit(_ file: String, _ content: String, in directory: String? = nil) {
        let directory = directory ?? folder
        FileManager.default.createFile(atPath: directory + "/" + file, contents: Data(content.utf8))
        run(in: directory, ["add", file])
        run(in: directory, ["commit", "-q", "-m", "change \(file)"])
    }

    /// A bare repository `origin.git` with `main`, and `folder` cloned from it.
    func makeClone() throws -> (base: String, origin: String) {
        let base = folder + "-remote"
        let origin = base + "/origin.git"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        run(in: base, ["init", "-q", "--bare", "-b", "main", origin])
        run(in: base, ["clone", "-q", origin, folder])
        commit("README.md", "hello")
        git("push", "-q", "-u", "origin", "main")
        git("remote", "set-head", "origin", "main")
        return (base, origin)
    }

    /// Branch names on the bare repository.
    func remoteBranches(_ origin: String) -> Set<String> {
        Set(run(in: origin, ["branch", "--format=%(refname:short)"]).split(separator: "\n").map(String.init))
    }

    @Test func findsMergedAndSquashMergedBranchesAndDeletesThem() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        git("init", "-q", "-b", "main")
        commit("README.md", "hello")

        // Merged normally.
        git("switch", "-q", "-c", "feature/merged")
        commit("a.txt", "a")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "merge", "feature/merged")

        // Squash-merged: same changes, one new commit on main.
        git("switch", "-q", "-c", "feature/squashed")
        commit("b.txt", "b1")
        commit("b.txt", "b2")
        git("switch", "-q", "main")
        git("merge", "-q", "--squash", "feature/squashed")
        git("commit", "-q", "-m", "squash")

        // Not merged.
        git("switch", "-q", "-c", "feature/open")
        commit("c.txt", "c")

        // Checked out and merged: never offered.
        git("switch", "-q", "main")
        git("switch", "-q", "-c", "current")

        let report = MergedBranches.report(at: folder)
        #expect(report.base == "main")
        #expect(report.currentBranch == "current")
        let reasons = Dictionary(uniqueKeysWithValues: report.branches.map { ($0.name, $0.reason) })
        #expect(reasons == ["feature/merged": .merged, "feature/squashed": .squashMerged])

        let result = MergedBranches.delete(report)
        #expect(Set(result.deleted) == ["feature/merged", "feature/squashed"])
        #expect(result.errors.isEmpty)
        let remaining = git("branch", "--format=%(refname:short)").split(separator: "\n").map(String.init)
        #expect(Set(remaining) == ["main", "current", "feature/open"])
    }

    @Test func remoteBranchesAreLeftAloneWithoutTheOption() throws {
        let (base, origin) = try makeClone()
        defer { try? FileManager.default.removeItem(atPath: base); try? FileManager.default.removeItem(atPath: folder) }

        git("switch", "-q", "-c", "feature/x")
        commit("x.txt", "x")
        git("push", "-q", "-u", "origin", "feature/x")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "merge", "feature/x")
        git("push", "-q", "origin", "main")

        let report = MergedBranches.report(at: folder)
        #expect(report.branches.map(\.name) == ["feature/x"])
        #expect(report.branches.allSatisfy { $0.isLocal && $0.remoteRef == nil })
        let result = MergedBranches.delete(report)
        #expect(result.deleted == ["feature/x"])
        #expect(remoteBranches(origin) == ["main", "feature/x"])
    }

    @Test func findsAndDeletesMergedRemoteBranches() throws {
        let (base, origin) = try makeClone()
        defer { try? FileManager.default.removeItem(atPath: base); try? FileManager.default.removeItem(atPath: folder) }

        // Local branch with a merged twin on the remote.
        git("switch", "-q", "-c", "feature/twin")
        commit("a.txt", "a")
        git("push", "-q", "-u", "origin", "feature/twin")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "merge twin", "feature/twin")

        // Remote only, squash-merged.
        git("switch", "-q", "-c", "feature/squashed")
        commit("b.txt", "b1")
        commit("b.txt", "b2")
        git("push", "-q", "origin", "feature/squashed")
        git("switch", "-q", "main")
        git("merge", "-q", "--squash", "feature/squashed")
        git("commit", "-q", "-m", "squash")
        git("branch", "-q", "-D", "feature/squashed")

        // Local branch merged, but a commit was pushed to its remote branch afterwards.
        git("switch", "-q", "-c", "feature/later")
        commit("c.txt", "c")
        git("push", "-q", "-u", "origin", "feature/later")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "merge later", "feature/later")
        git("switch", "-q", "feature/later")
        commit("c.txt", "c2")
        git("push", "-q", "origin", "feature/later")
        git("reset", "-q", "--hard", "HEAD~1")

        // Remote only, not merged.
        git("switch", "-q", "-c", "feature/open", "main")
        commit("d.txt", "d")
        git("push", "-q", "origin", "feature/open")
        git("switch", "-q", "main")
        git("branch", "-q", "-D", "feature/open")

        git("push", "-q", "origin", "main")

        let report = MergedBranches.report(at: folder, includeRemote: true)
        #expect(report.includesRemote)
        let branches = Dictionary(uniqueKeysWithValues: report.branches.map { ($0.name, $0) })
        #expect(Set(branches.keys) == ["feature/twin", "feature/later", "origin/feature/squashed"])
        #expect(branches["feature/twin"]?.remoteRef == "origin/feature/twin")
        #expect(branches["feature/later"]?.remoteRef == nil)
        #expect(branches["origin/feature/squashed"]?.isLocal == false)
        #expect(branches["origin/feature/squashed"]?.reason == .squashMerged)
        #expect(!report.branches.contains { $0.name.hasSuffix("main") || $0.name.hasSuffix("HEAD") })

        let result = MergedBranches.delete(report)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(Set(result.deleted) == [
            "feature/twin", "origin/feature/twin", "feature/later", "origin/feature/squashed"
        ])
        #expect(result.branches.isEmpty)
        #expect(remoteBranches(origin) == ["main", "feature/later", "feature/open"])
    }

    @Test func reportsAFailedRemoteDeleteAndKeepsTheBranch() throws {
        let (base, origin) = try makeClone()
        defer { try? FileManager.default.removeItem(atPath: base); try? FileManager.default.removeItem(atPath: folder) }

        git("switch", "-q", "-c", "feature/x")
        commit("x.txt", "x")
        git("push", "-q", "-u", "origin", "feature/x")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", "-m", "merge", "feature/x")
        git("push", "-q", "origin", "main")

        let report = MergedBranches.report(at: folder, includeRemote: true)
        #expect(report.branches.first?.remoteRef == "origin/feature/x")

        // Someone pushes to the branch after our last fetch: the delete must not drop that commit.
        let other = base + "/other"
        run(in: base, ["clone", "-q", "-b", "feature/x", origin, other])
        commit("y.txt", "y", in: other)
        run(in: other, ["push", "-q", "origin", "feature/x"])

        let result = MergedBranches.delete(report)
        #expect(result.deleted == ["feature/x"])
        #expect(result.errors.count == 1)
        #expect(result.errors.first?.hasPrefix("origin/feature/x: ") == true)
        // The local branch is gone; the remote one is offered again on its own.
        #expect(result.branches.map(\.name) == ["origin/feature/x"])
        #expect(result.branches.first?.isLocal == false)
        #expect(remoteBranches(origin) == ["main", "feature/x"])
    }
}
