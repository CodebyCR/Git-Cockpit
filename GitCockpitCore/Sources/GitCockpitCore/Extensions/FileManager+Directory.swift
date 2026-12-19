//
//  FileManager+Directory.swift
//  GitCockpitCore
//
//  Directory check without the `UnsafeMutablePointer<ObjCBool>` of `fileExists(atPath:isDirectory:)`,
//  so callers stay free of unsafe code under strict memory safety.
//

import Foundation

extension FileManager {
    /// Whether `path` is an existing folder. Like `fileExists(atPath:isDirectory:)`, a symlink to a
    /// folder counts as a folder.
    public func directoryExists(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
