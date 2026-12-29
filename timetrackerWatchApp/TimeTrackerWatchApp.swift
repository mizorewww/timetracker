import SwiftUI

@main
struct TimeTrackerWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = WatchAppStore()

    var body: some Scene {
        WindowGroup {
            WatchHomeView(store: store)
                .task {
                    store.activate()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    store.handleScenePhaseChange(newPhase)
                }
        }
    }
}
