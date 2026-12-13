//
//  SidebarRegister.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 05.04.24.
//

import Foundation

final class SidebarRegister: Identifiable, Hashable, Sendable {
    let id: UUID
    let displayedName: String
    let icon: String
    let path: String?

    init(displayedName: String, icon: String, path: String? = nil) {
        self.id = UUID()
        self.displayedName = String(displayedName)
        self.icon = icon
        self.path = path
    }

    convenience init(path: String) {
        self.init(displayedName: URL(fileURLWithPath: path).lastPathComponent, icon: "folder", path: path)
    }

    static func == (lhs: SidebarRegister, rhs: SidebarRegister) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension SidebarRegister {
    static let allRepositorys = SidebarRegister(
        displayedName: String(localized: "All Repositorys"),
        icon: "folder")

    static let paths = SidebarRegister(
        displayedName: String(localized: "Search Paths"),
        icon: "folder")

    static let tags = SidebarRegister(
        displayedName: String(localized: "Tags"),
        icon: "tag")

    static let gitHub = SidebarRegister(
        displayedName: String(localized: "GitHub"),
        icon: "person.crop.circle")

    static let gitConfig = SidebarRegister(
        displayedName: String(localized: "Git Configuration"),
        icon: "person.text.rectangle")

    @MainActor private static var allCases: [SidebarRegister] = []
    @MainActor private static var searchPathRegister: [SidebarRegister] = []

    @MainActor
    static func allRepositoryCases() -> [SidebarRegister] {
        allCases.append(.allRepositorys)

        allCases.append(contentsOf: searchPathRegister)

        print("Use all cases")
        return Array(Set(allCases))
    }

    @MainActor
    public static func addSearchPathRegister(_ path: String) {
        let searchRegister = SidebarRegister(path: path)
        searchPathRegister.append(searchRegister)
        searchPathRegister.sort(by: { $0.displayedName < $1.displayedName })
        print("Count \(searchPathRegister.count)")
    }

//    static func allRepositoryCase(searchPaths: [SearchPathModel]) -> [SidebarRegister] {
//        var allCases: [SidebarRegister] = []
//
//        return allCases
//    }

    static func allOtherCases() -> [SidebarRegister] {
        [.paths, .tags, .gitConfig]
    }
}
