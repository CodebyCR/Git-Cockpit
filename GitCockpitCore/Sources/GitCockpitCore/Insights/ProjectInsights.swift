//
//  ProjectInsights.swift
//  GitCockpitCore
//
//  Code statistics of a local repository via Project-Info: languages, lines, history, TODOs.
//

import Foundation
// Re-exported so the app, CLI and MCP server can use `ProjectReport` and friends with one import.
@_exported import Project_Info

public enum ProjectInsights {
    /// Scans the folder at `path`. Uses `git ls-files` when it is a repository (respects .gitignore).
    /// - Parameter includeHistory: Also walks the git history for the growth chart (slower on big repos).
    /// `@concurrent`: always runs off the caller's actor, so the app's main thread stays free while scanning.
    @concurrent
    public static func report(at path: String, includeHistory: Bool = true) async throws -> ProjectReport {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CockpitError.invalidInput("No folder at \(path)")
        }
        var scanner = ProjectScanner(root: URL(fileURLWithPath: path))
        scanner.includeHistory = includeHistory
        scanner.largestFileCount = 10
        return try await scanner.scan()
    }
}
