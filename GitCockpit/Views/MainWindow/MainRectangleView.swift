//
//  MainRectangleView.swift
//
//  Created by Christoph Rohde on 29.05.23.
//

import SwiftUI

// ! deprecated
struct MainRectangleView: View {
    private let width: CGFloat
    private let height: CGFloat

    @Environment(AppDataStore.self)
    private var dataStore

    @State
    private var isPresented: Bool = false

    @State
    private var selectedRepo: RepositoryModel?

    public init(width: CGFloat = 1.0, height: CGFloat = 1.0) {
        self.width = width
        self.height = height
    }

    var body: some View {
        ZStack {
            RepoGridView(repos: dataStore.repositories, selectedRepo: selectedRepo)
        }
        .navigationTitle(SidebarRegister.allRepositorys.displayedName)
        .inspector(isPresented: $isPresented) {
//            RepoInspectorView($)
        }
//        .inspectorColumnWidth(min: 400, ideal: 420, max: 500)
        .toolbar {
            ToolbarView(detailsAreVisible: $isPresented)
        }
    }

//    .onAppear {
//      self.isPresented = selectedRepo != nil
//    }

//    // Aktualisierung des Wrappers, wenn sich selectedObject ändert
//    .onChange(of: selectedObject) { _ in
//      self.isPresented = selectedRepo != nil
//    }
}

#Preview("MainRectangleView") {
    MainRectangleView(width: 0.9, height: 0.9)
        .environment(AppDataStore.preview)
        .frame(width: 600)
}
