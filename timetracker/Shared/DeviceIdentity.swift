import Foundation

nonisolated enum DeviceIdentityPlatform: String, CaseIterable, Sendable {
    case mac
    case ios
    case watch

    static var current: DeviceIdentityPlatform {
        #if targetEnvironment(macCatalyst)
        .mac
        #elseif os(watchOS)
        .watch
        #else
        .ios
        #endif
    }
}

/// Identifies this installation in synced rows, e.g. `ios-<UUID>`.
nonisolated enum DeviceIdentity {
    static let storageKey = "TimeTrackerDeviceID"

    static let current = loadOrCreate(in: .standard)

    static func loadOrCreate(in defaults: UserDefaults) -> String {
        if let existing = defaults.string(forKey: storageKey) {
            return existing
        }
        let identifier = "\(DeviceIdentityPlatform.current.rawValue)-\(UUID().uuidString)"
        defaults.set(identifier, forKey: storageKey)
        return identifier
    }
}
