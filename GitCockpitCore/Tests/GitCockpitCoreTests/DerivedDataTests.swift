import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Derived data")
final class DerivedDataTests {
    let root: String
    let store: CockpitStore
    let letters = "aaxbhlhyvxkhypdmzbobaofestxd"

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "derived-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = CockpitStore.canonicalPath(folder.path)
        store = try CockpitStore.inMemory()
        try store.addSearchPath(root)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    @discardableResult
    private func folder(_ path: String) throws -> String {
        let full = path.hasPrefix("/") ? path : root + "/" + path
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    @discardableResult
    private func derivedData(_ path: String, workspace: String? = nil) throws -> String {
        let full = try folder(path)
        try folder(full + "/Build")
        try Data(count: 50_000).write(to: URL(fileURLWithPath: full + "/Build/output.o"))
        if let workspace {
            let data = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": workspace], format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: full + "/info.plist"))
        }
        return full
    }

    private func repository(_ name: String) throws -> String {
        let path = try folder(name)
        #expect(Git(path: path).runReportingErrors("init", "-q").succeeded)
        return path
    }

    @Test func findsFoldersWithTheirProject() async throws {
        let app = try repository("App")
        try folder("App/App.xcodeproj")
        let project = try store.registerLocalRepository(at: app)
        let current = try derivedData("App-\(letters)", workspace: app + "/App.xcodeproj")
        let orphan = try derivedData("Old-\(letters)", workspace: root + "/Old/Old.xcodeproj")
        let unmounted = try derivedData("Away-\(letters)", workspace: "/Volumes/not-mounted-\(letters)/Away.xcodeproj")
        // Looks like one by name only.
        try folder("Fake-\(letters)")
        // Inside a repository: only on request.
        try derivedData("App/DerivedData")

        let found = try await store.derivedDataFolders()
        #expect(Set(found.map(\.path)) == [current, orphan, unmounted])
        let byPath = Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0) })
        #expect(byPath[current]?.projectID == project.id && byPath[current]?.isOrphan == false)
        #expect(byPath[orphan]?.projectID == nil && byPath[orphan]?.isOrphan == true)
        #expect(byPath[unmounted]?.isOrphan == .some(nil))
        #expect((byPath[current]?.sizeInBytes ?? 0) >= 50_000)
        #expect(byPath[current]?.lastModified != nil)
    }

    @Test func findsBuildFoldersOnRequestUnlessTracked() async throws {
        let app = try repository("App")
        try "// swift-tools-version: 6.0".write(toFile: app + "/Package.swift", atomically: true, encoding: .utf8)
        try folder("App/.build/debug")
        try folder("App/Sub/.build")
        let data = try derivedData("App/DerivedData")
        #expect(Set(try await store.derivedDataFolders(includeBuildFolders: true).map(\.path)) == [app + "/.build", data])

        #expect(Git(path: app).runReportingErrors("add", "-f", "DerivedData").succeeded)
        #expect(try await store.derivedDataFolders(includeBuildFolders: true).map(\.path) == [app + "/.build"])
        #expect(try await !(store.deleteDerivedData([data], trash: false)[0].isDeleted))
    }

    @Test func deletesOnlyBuildOutput() async throws {
        let app = try repository("App")
        let good = try derivedData("App-\(letters)")
        let xcode = try derivedData("xcode-elsewhere/Tool-\(letters)")
        let outside = FileManager.default.temporaryDirectory.appending(path: "X\(UUID().uuidString)/Out-\(letters)").path
        try derivedData(outside)
        defer { try? FileManager.default.removeItem(atPath: (outside as NSString).deletingLastPathComponent) }

        let results = try await store.deleteDerivedData(
            [good, app, root, outside, root + "/missing", xcode], trash: false,
            xcodeFolder: URL(fileURLWithPath: root + "/xcode-elsewhere")
        )
        #expect(results.map(\.isDeleted) == [true, false, false, false, false, true])
        #expect(!FileManager.default.fileExists(atPath: good))
        #expect(FileManager.default.fileExists(atPath: app) && FileManager.default.fileExists(atPath: outside))
    }

    @Test func aFolderInUseIsKept() async throws {
        let path = try derivedData("App-\(letters)")
        let handle = try #require(FileHandle(forReadingAtPath: path + "/Build/output.o"))
        #expect(try await store.derivedDataFolders().first?.inUseBy.isEmpty == false)
        #expect(try await store.deleteDerivedData([path], trash: false).first?.error?.contains("In use") == true)
        try handle.close()
        #expect(try await store.deleteDerivedData([path], trash: false).first?.isDeleted == true)
    }

    @Test func toolsNeedPaths() async throws {
        let path = try derivedData("App-\(letters)")
        let connection = try await MCPTestConnection(store: store)
        let found = try await connection.callTool("find_derived_data", #"{"include_xcode_folder":false}"#)
        #expect(found.text.contains(path), "\(found.text)")
        #expect(try await connection.callTool("delete_derived_data", "{}").isError)
        #expect(try await connection.callTool("delete_derived_data", #"{"paths":["\#(path)"],"trash":false}"#).text.contains(#""is_deleted" : true"#))
        await connection.close()
    }
}
