import Foundation

nonisolated extension AnalyticsStore {
    func cachedSnapshot(
        for range: AnalyticsRange,
        evaluationKey: AnalyticsEvaluationCacheKey
    ) -> AnalyticsSnapshot? {
        guard snapshotEvaluationKeys[range] == evaluationKey else { return nil }
        return snapshots[range]
    }

    /// A running timer asks for a new snapshot every minute, so old ones go
    /// even while no record changes.
    mutating func cache(_ snapshot: TaskAnalyticsSnapshot, for request: TaskAnalyticsSnapshotRequest) {
        if taskSnapshots.count >= Self.maximumTaskSnapshotCount { taskSnapshots.removeAll() }
        taskSnapshots[request] = snapshot
    }

    mutating func invalidateSnapshots() {
        snapshots.removeAll(keepingCapacity: true)
        snapshotEvaluationKeys.removeAll(keepingCapacity: true)
        taskSnapshots.removeAll(keepingCapacity: true)
    }
}
