import Foundation
import SwiftData

/// Serializes synced preference writes with every other store writer. Settings
/// scenes must not resolve preference rows from a stale context, because timer
/// admission and other commands read those rows under the store lock.
@MainActor
struct StoreScopedPreferenceCommandCoordinator {
    typealias Value = (key: AppPreferenceKey, value: any Encodable)

    let session: StoreMutationSession
    var nowProvider: () -> Date = Date.init

    /// `applyingLocalMutation` couples a synchronous device-local change (a
    /// Keychain write) with the synced one: neither happens without the other.
    func set(_ values: [Value], applyingLocalMutation: () throws -> Void = {}) throws {
        try session.withFreshMutationContext { context in
            try applyingLocalMutation()
            let now = nowProvider()
            for (key, value) in values {
                try set(key.rawValue, to: PreferenceJSON.encode(value), at: now, in: context)
            }
        }
    }

    private func set(_ key: String, to valueJSON: String, at now: Date, in context: ModelContext) throws {
        let existing = try context.fetch(
            FetchDescriptor<SyncedPreference>(predicate: #Predicate { $0.key == key })
        ).deduplicatedByID()
        let target: SyncedPreference
        if let latest = SyncedPreferenceService.latestByKey(existing)[key], latest.deletedAt == nil {
            target = latest
        } else {
            target = SyncedPreference(key: key, valueJSON: valueJSON, deviceID: DeviceIdentity.current)
            context.insert(target)
        }
        target.valueJSON = valueJSON
        let others = existing.filter { $0 !== target }
        for duplicate in others where duplicate.deletedAt == nil {
            duplicate.markDeleted(at: now, deviceID: DeviceIdentity.current)
        }
        // A tombstone wins an exact tie, so this write has to be newer than
        // every other record of the key.
        target.markMutated(
            at: PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: others.map(\.updatedAt)),
            deviceID: DeviceIdentity.current
        )
    }
}
