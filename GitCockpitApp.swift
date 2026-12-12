////
////  Created by Christoph Rohde on 28.05.23.
////
//
import SwiftUI

@main
struct GitCockpitApp: App {
    @AppStorage("themeMode") private var themeMode: ThemeMode = .system

    @State private var dataStore = AppDataStore()
    @State private var gitHub = GitHubSession()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 900, minHeight: 560)
                .translucentWindow()
                .environment(dataStore)
                .environment(gitHub)
                .onChange(of: themeMode, initial: true) {
                    // Applies to all windows and, unlike preferredColorScheme(nil), can switch back to "System".
                    NSApp.appearance = themeMode.appearance
                }
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandMenuView(themeMode: $themeMode, dataStore: dataStore)
        }

        Settings {
            SettingsView(themeMode: $themeMode)
                .environment(dataStore)
                .environment(gitHub)
        }
    }
}
