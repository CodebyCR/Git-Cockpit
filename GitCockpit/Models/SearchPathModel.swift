//
//  SearchPathModel.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 14.11.23.
//

import Foundation

/// A folder that is scanned recursively for local git repositories.
struct SearchPathModel: Identifiable, Hashable, Codable, Sendable {
    let path: String

    var id: String { path }

    var displayName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    init(path: String) {
        self.path = path
    }

    var sidebarRegister: SidebarRegister {
        SidebarRegister(displayedName: displayName, icon: "folder")
    }
}
