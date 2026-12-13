//
//  ContentView.swift
//
//  Created by Christoph Rohde on 28.05.23.
//

import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationManagerView()
    }
}

#Preview("ContentView") {
    ContentView()
        .environment(AppDataStore.preview)
        .environment(GitHubSession())
}
