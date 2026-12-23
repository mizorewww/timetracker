import Foundation

nonisolated struct AnalyticsStore {
    static let maximumTaskSnapshotCount = 24

    var snapshots: [AnalyticsRange: AnalyticsSnapshot] = [:]
    var snapshotEvaluationKeys: [AnalyticsRange: AnalyticsEvaluationCacheKey] = [:]
    var taskSnapshots: [TaskAnalyticsSnapshotRequest: TaskAnalyticsSnapshot] = [:]

    mutating func storeSnapshot(
        _ snapshot: AnalyticsSnapshot,
        evaluationKey: AnalyticsEvaluationCacheKey
    ) {
        snapshots[snapshot.range] = snapshot
        snapshotEvaluationKeys[snapshot.range] = evaluationKey
    }
}
