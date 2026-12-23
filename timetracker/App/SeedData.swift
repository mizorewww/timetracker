import Foundation
import SwiftData

@MainActor
enum SeedData {
    /// Tombstones every live user row; the caller's atomic mutation commits.
    /// CloudKit user-fact models retain a tombstone so offline devices receive
    /// the reset instead of resurrecting old rows. Rows already tombstoned stay
    /// as they are so the reset does not re-export the deletion history.
    static func clearAll(
        context: ModelContext,
        includesPreferences: Bool
    ) throws {
        let now = Date()
        let deviceID = DeviceIdentity.current
        for model in TimeTrackerModelRegistry.currentModels
            where includesPreferences || model != SyncedPreference.self
        {
            try tombstoneLiveRows(of: model, context: context, now: now, deviceID: deviceID)
        }
    }

    private static func tombstoneLiveRows<Model: PersistentModel>(
        of _: Model.Type,
        context: ModelContext,
        now: Date,
        deviceID: String
    ) throws {
        let rows = try context.fetch(FetchDescriptor<Model>())
            .compactMap { $0 as? any SoftDeletablePersistentUUIDModel }
            .filter { $0.deletedAt == nil }
        for row in rows {
            row.markDeleted(at: now, deviceID: deviceID)
        }
    }
}

#if DEBUG
extension SeedData {
    /// Deletes everything there is before it seeds, so it does nothing in the
    /// user's own store.
    static func replaceWithDemoData(context: ModelContext) throws {
        guard AppDemoDataConfiguration.usesDemoStore else { return }
        try clearAll(context: context, includesPreferences: false)
        try buildDemoData(context: context)
    }
}
#endif
