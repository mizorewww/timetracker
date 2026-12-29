import Foundation

nonisolated protocol PersistentUUIDModel {
    var id: UUID { get }
    var createdAt: Date { get }
    var updatedAt: Date { get }
    var deletedAt: Date? { get }
    var deviceID: String { get }
}

nonisolated protocol SoftDeletablePersistentUUIDModel:
    AnyObject,
    PersistentUUIDModel
{
    var id: UUID { get set }
    var createdAt: Date { get set }
    var updatedAt: Date { get set }
    var deletedAt: Date? { get set }
    var deviceID: String { get set }
}

nonisolated protocol ClientMutationTrackedModel: AnyObject {
    var clientMutationID: UUID { get set }
}

nonisolated enum PersistentLWWMutationDate {
    /// Returns the preferred wall-clock date when it already wins, otherwise
    /// advances by one CloudKit-safe millisecond. `Date` values are represented
    /// as Unix-epoch milliseconds by CloudKit, so `Double.nextUp` is too small
    /// to remain ordered after a sync round trip.
    static func strictlyDominating(
        preferred: Date,
        observed dates: Date...
    ) -> Date {
        strictlyDominating(preferred: preferred, observed: dates)
    }

    static func strictlyDominating(
        preferred: Date,
        observed dates: [Date]
    ) -> Date {
        guard let latest = dates.max() else { return preferred }
        // Two milliseconds leaves one full persisted tick even when converting
        // between Date's reference epoch and CloudKit's Unix-millisecond value
        // lands immediately below an integer boundary.
        return max(preferred, latest.addingTimeInterval(0.002))
    }
}

nonisolated extension Sequence where Element: PersistentUUIDModel {
    func deduplicatedByID() -> [Element] {
        var indexesByID: [UUID: Int] = [:]
        var result: [Element] = []

        for element in self {
            if let existingIndex = indexesByID[element.id] {
                if element.isPreferred(over: result[existingIndex]) {
                    result[existingIndex] = element
                }
            } else {
                indexesByID[element.id] = result.count
                result.append(element)
            }
        }

        return result
    }

    func latestByID() -> [UUID: Element] {
        deduplicatedByID().reduce(into: [:]) { result, element in
            result[element.id] = element
        }
    }

    /// Resolves last-write-wins before hiding tombstones. Filtering first can
    /// expose an older active duplicate after a newer deletion arrives via iCloud.
    func visibleDeduplicatedByID() -> [Element] {
        deduplicatedByID().filter { $0.deletedAt == nil }
    }
}

nonisolated extension PersistentUUIDModel {
    /// Deterministic LWW order: newer `updatedAt`, tombstone on a
    /// tie, newer `createdAt`, then device and mutation identity.
    func isPreferred(over other: Self) -> Bool {
        if updatedAt != other.updatedAt {
            return updatedAt > other.updatedAt
        }
        if (deletedAt == nil) != (other.deletedAt == nil) {
            return deletedAt != nil
        }
        if createdAt != other.createdAt {
            return createdAt > other.createdAt
        }
        if deviceID != other.deviceID {
            return deviceID > other.deviceID
        }
        if let mutation = self as? ClientMutationTrackedModel,
           let otherMutation = other as? ClientMutationTrackedModel,
           mutation.clientMutationID != otherMutation.clientMutationID
        {
            return mutation.clientMutationID > otherMutation.clientMutationID
        }
        if let segment = self as? TimeSegment,
           let otherSegment = other as? TimeSegment,
           segment.deterministicConflictKey != otherSegment.deterministicConflictKey
        {
            return segment.deterministicConflictKey > otherSegment.deterministicConflictKey
        }
        return false
    }
}

nonisolated extension Sequence where Element: PersistentUUIDModel {
    /// One winner per key among rows that several devices may have made for it,
    /// tombstones included.
    func logicalWinners<Key: Hashable>(by key: (Element) -> Key) -> [Key: Element] {
        reduce(into: [:]) { winners, row in
            let key = key(row)
            if let current = winners[key], row.isPreferredLogicalWinner(over: current) == false { return }
            winners[key] = row
        }
    }
}

nonisolated extension PersistentUUIDModel {
    /// LWW order for rows that share a logical key but not a UUID; the row ID
    /// breaks the final tie so exactly one winner exists.
    func isPreferredLogicalWinner(over other: Self) -> Bool {
        if isPreferred(over: other) {
            return true
        }
        if other.isPreferred(over: self) {
            return false
        }
        return id > other.id
    }
}

nonisolated extension SoftDeletablePersistentUUIDModel {
    /// Stamps a local write so that it wins LWW against the previous value, even
    /// one from a device whose clock runs ahead.
    func markMutated(at date: Date, deviceID: String) {
        updatedAt = PersistentLWWMutationDate.strictlyDominating(preferred: date, observed: updatedAt)
        self.deviceID = deviceID
        (self as? ClientMutationTrackedModel)?.clientMutationID = UUID()
    }

    func markDeleted(at date: Date, deviceID: String) {
        markMutated(at: date, deviceID: deviceID)
        deletedAt = updatedAt
    }
}

private nonisolated extension TimeSegment {
    var deterministicConflictKey: String {
        [
            sessionID.uuidString,
            taskID.uuidString,
            String(startedAt.timeIntervalSinceReferenceDate),
            endedAt.map { String($0.timeIntervalSinceReferenceDate) } ?? "active",
            sourceRaw,
            deletedAt.map { String($0.timeIntervalSinceReferenceDate) } ?? "visible",
        ].joined(separator: "|")
    }
}

extension TaskNode: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskCategory: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskCategoryAssignment: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TimeSession: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TimeSegment: SoftDeletablePersistentUUIDModel {}
extension PomodoroRun: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension CountdownEvent: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension SyncedPreference: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension ChecklistItem: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension ChecklistItemVisual: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension InboxItem: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension InboxSuggestion: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskRecurrenceRule: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskRecurrenceOccurrence: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskQuantityGoal: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension TaskQuantityEntry: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
extension PageLine: SoftDeletablePersistentUUIDModel, ClientMutationTrackedModel {}
