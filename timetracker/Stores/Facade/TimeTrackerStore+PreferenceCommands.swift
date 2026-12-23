import Foundation
import SwiftData

extension TimeTrackerStore {
    func setAllowParallelTimers(_ value: Bool) throws {
        try setPreference(.allowParallelTimers, to: value)
    }

    func setShowGrossAndWallTogether(_ value: Bool) throws {
        try setPreference(.showGrossAndWallTogether, to: value)
    }

    func setPomodoroPlans(_ plans: [PomodoroPlan]) throws {
        try setPreference(
            .pomodoroPlans, to: AppPreferenceValueSanitizer.pomodoroPlans(plans)
        )
    }

    func setPreference(_ key: AppPreferenceKey, to value: any Encodable) throws {
        try performStoreCommand(
            eventsForOutcome: { _ in [.preferenceChanged(key: key.rawValue)] }
        ) { session in
            try StoreScopedPreferenceCommandCoordinator(
                session: session
            ).set([(key, value)])
        }
    }

    var syncStatus: SyncStatus {
        SyncStatus(
            mode: AppCloudSync.persistenceMode,
            containerIdentifier: AppCloudSync.containerIdentifier,
            deviceID: DeviceIdentity.current,
            lastError: AppCloudSync.lastError,
            accountCheck: cloudAccountCheck
        )
    }
}
