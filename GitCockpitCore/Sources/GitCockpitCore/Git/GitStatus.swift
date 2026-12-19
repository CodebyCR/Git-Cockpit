import Foundation

/// Working copy state of one clone, read with the `git` command line tool.
public struct GitStatus: Codable, Hashable, Sendable {
    public var path: String
    public var branch: String?
    /// Short hash of HEAD.
    public var head: String?
    public var lastCommitDate: Date?
    public var lastCommitSubject: String?
    /// Tracking branch, e.g. `origin/main`.
    public var upstream: String?
    /// Commits not yet pushed / not yet pulled (relative to the tracking branch).
    public var ahead: Int?
    public var behind: Int?
    /// Number of changed or untracked files.
    public var uncommittedChanges: Int

    public var isClean: Bool { uncommittedChanges == 0 && (ahead ?? 0) == 0 }

    public static func read(at path: String) -> GitStatus {
        let git = Git(path: path)
        var status = GitStatus(path: path, uncommittedChanges: 0)

        status.branch = git.run("rev-parse", "--abbrev-ref", "HEAD").flatMap { $0 == "HEAD" ? nil : $0 }
        if let log = git.run("log", "-1", "--format=%h%x1f%ct%x1f%s") {
            let fields = log.components(separatedBy: "\u{1f}")
            status.head = fields.first
            if fields.count > 1, let seconds = TimeInterval(fields[1]) {
                status.lastCommitDate = Date(timeIntervalSince1970: seconds)
            }
            if fields.count > 2 { status.lastCommitSubject = fields[2] }
        }
        status.upstream = git.run("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}")
        if status.upstream != nil, let counts = git.run("rev-list", "--left-right", "--count", "HEAD...@{u}") {
            let numbers = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if numbers.count == 2 { (status.ahead, status.behind) = (numbers[0], numbers[1]) }
        }
        status.uncommittedChanges = git.run("status", "--porcelain")?
            .split(whereSeparator: \.isNewline).count ?? 0
        return status
    }
}

/// Minimal synchronous wrapper around `/usr/bin/git`.
struct Git {
    let path: String

    /// Trimmed standard output, or nil if git failed.
    func run(_ arguments: String...) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // --no-optional-locks: reading must not rewrite the index (that would change .git timestamps).
        process.arguments = ["--no-optional-locks", "-C", path] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    /// Runs a git command that changes something; returns success and the combined output (the
    /// error message when it failed).
    func runReportingErrors(_ arguments: String...) -> (succeeded: Bool, output: String) {
        runReportingErrors(arguments)
    }

    func runReportingErrors(_ arguments: [String]) -> (succeeded: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return (false, error.localizedDescription) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus == 0, text)
    }
}
