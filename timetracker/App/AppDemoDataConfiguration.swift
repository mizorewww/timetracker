#if DEBUG
import Foundation

/// Debug-only demo data in a store of its own, renewed at every launch with
/// `-TimeTrackerAutomaticDemoDataModeOverride replaceOnLaunch`. A saved
/// default does not count, or the app would quietly keep the wrong store.
enum AppDemoDataConfiguration {
    /// Demo writes are confined to the demo store: seeding the user's own one
    /// would delete the real data and sync that to iCloud.
    static let usesDemoStore = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[
        "TimeTrackerAutomaticDemoDataModeOverride"
    ] as? String == "replaceOnLaunch"

    static var persistentStoreURL: URL {
        AppCloudSync.persistentStoreURL
            .deletingLastPathComponent()
            .appendingPathComponent("TimeTracker-Demo.store")
    }
}
#endif
