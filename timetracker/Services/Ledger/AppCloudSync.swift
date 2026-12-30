import CloudKit
import Foundation
import OSLog
import SwiftData

/// Device-local CloudKit configuration and the persistence mode the current
/// launch actually opened. CloudKit mirroring syncs and merges records; reads
/// resolve duplicates with the deterministic LWW order.
enum AppCloudSync {
    static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "CloudSync"
    )

    nonisolated static let containerIdentifier =
        "iCloud.me.mezorewww.timetracker"
    nonisolated static let enabledKey = "TimeTrackerCloudSyncEnabled"
    nonisolated static let modeKey = "TimeTrackerPersistenceMode"
    nonisolated static let errorKey = "TimeTrackerPersistenceError"
    nonisolated static let modeICloud = "iCloud"
    nonisolated static let modeLocal = "Local"
    nonisolated static let modeLocalFallback = "Local fallback"
    nonisolated static let modeInMemoryFallback =
        "In-memory fallback"
    nonisolated static let modeDemoData = "Demo data"

    /// Named apart from the pre-UIKit "TimeTracker" store, which stays on disk
    /// unopened because its schema is no longer readable.
    static var persistentStoreURL: URL {
        ModelConfiguration(
            "TimeTrackerLedger",
            schema: nil,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        ).url
    }

    #if WITHOUT_ICLOUD
    /// The public nightly (`make nightly`) is not signed with
    /// the iCloud entitlement: CloudKit ends a process that lacks it.
    nonisolated static let isAvailable = false
    #else
    nonisolated static let isAvailable = true
    #endif

    /// Takes effect on the next launch.
    nonisolated static var isEnabled: Bool {
        guard isAvailable else { return false }
        if AppDefaults.shared.object(forKey: enabledKey) == nil {
            return true
        }
        return AppDefaults.shared.bool(forKey: enabledKey)
    }

    static var persistenceMode: String {
        AppDefaults.shared.string(forKey: modeKey) ?? modeLocal
    }

    static var lastError: String? {
        AppDefaults.shared.string(forKey: errorKey)
    }

    static var persistenceWriteSafety: PersistenceWriteSafety {
        persistenceMode == modeInMemoryFallback ? .ephemeral(lastError) : .ready
    }

    static var allowsUserWrites: Bool {
        persistenceWriteSafety == .ready
    }

    static func requireUserWritesAllowed() throws {
        guard allowsUserWrites else {
            throw PersistenceWriteError.blocked(persistenceWriteSafety.message)
        }
    }

    /// Whether to check the iCloud account automatically: every launch except
    /// test and demo ones, whose stores never sync.
    static var checksCloudAccountAutomatically: Bool {
        isAvailable && AppRuntimeEnvironment.isTestHost == false && persistenceMode != modeDemoData
    }

    static func setEnabled(_ isEnabled: Bool) {
        AppDefaults.shared.set(isEnabled, forKey: enabledKey)
    }

    static func recordMode(_ mode: String, error: String? = nil) {
        AppDefaults.shared.set(mode, forKey: modeKey)
        if let error {
            AppDefaults.shared.set(error, forKey: errorKey)
        } else {
            AppDefaults.shared.removeObject(forKey: errorKey)
        }
    }

    static func recordLocalFallback(error: Error) {
        recordMode(modeLocalFallback, error: error.localizedDescription)
        logger.error("CloudKit storage fell back to local store: \(error.localizedDescription, privacy: .public)")
    }

    static func recordEmergencyInMemoryFallback(error: Error) {
        recordMode(
            modeInMemoryFallback,
            error: String(format: AppStrings.localized("sync.temporaryStoreError"), error.localizedDescription)
        )
        logger.fault("Persistent storage fell back to in-memory store: \(error.localizedDescription, privacy: .public)")
    }

    static func checkAccountStatus() async -> CloudAccountCheckResult {
        let result: CloudAccountCheckResult
        do {
            switch try await CKContainer(identifier: containerIdentifier).accountStatus() {
            case .available:
                result = .available
            case .noAccount:
                result = .unavailable(.noAccount)
            case .restricted:
                result = .unavailable(.restricted)
            case .couldNotDetermine:
                result = .unavailable(.couldNotDetermine)
            case .temporarilyUnavailable:
                result = .unavailable(.temporarilyUnavailable)
            @unknown default:
                result = .unavailable(.unknown)
            }
        } catch {
            result = .failed(message: error.localizedDescription)
        }
        logger.info("CloudKit account check completed: \(String(describing: result), privacy: .public)")
        return result
    }
}
