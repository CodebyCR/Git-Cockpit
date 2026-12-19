import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Merged branches")
struct MergedBranchesTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "merged-\(UUID().uuidString)").path

    /// Runs git in the test repository and fails the test on errors.
    @discardableResult
    func git(_ arguments: String...) -> String {
        let outcome = Git(path: folder).runReportingErrors(
            ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
        )
        #expect(outcome.succeeded, "git \(arguments.joined(separator: " ")): \(outcome.output)")
        return outcome.output
    }

    func commit(_ file: String, _ content: String) {
        FileManager.default.createFile(atPath: folder + "/" + file, contents: Data(content.utf8))
        git("add", file)
        git("commit", "-q", "-m", "change \(file)")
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
}
