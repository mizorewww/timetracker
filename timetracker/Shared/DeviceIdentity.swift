import Foundation

/// Identifies this installation in synced rows, e.g. `ios-<UUID>`.
nonisolated enum DeviceIdentity {
    static let storageKey = "TimeTrackerDeviceID"

    static let current = loadOrCreate(in: .standard)

    static func loadOrCreate(in defaults: UserDefaults) -> String {
        if let existing = defaults.string(forKey: storageKey) {
            return existing
        }
        #if targetEnvironment(macCatalyst)
        let platform = "mac"
        #else
        let platform = "ios"
        #endif
        let identifier = "\(platform)-\(UUID().uuidString)"
        defaults.set(identifier, forKey: storageKey)
        return identifier
    }
}
