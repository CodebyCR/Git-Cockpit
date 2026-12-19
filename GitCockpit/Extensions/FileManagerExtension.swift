//
//  FileManagerExtension.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 04.04.24.
//

import Foundation
import GitCockpitCore

nonisolated extension FileManager {
    func isExistingDirectory(_ path: consuming String) -> Bool {
        directoryExists(atPath: path.replacingOccurrences(of: "%20", with: " "))
    }

    func filterOnFolders(from filePaths: consuming [String]) -> [String] {
        var folderPaths: [String] = []
        for path in filePaths where isExistingDirectory(path) {
            folderPaths.append( consume path)
        }

        return folderPaths
    }
}
