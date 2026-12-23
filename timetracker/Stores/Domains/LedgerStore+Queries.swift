import Foundation

extension LedgerStore {
    nonisolated static let maximumRecentSegmentsPerTask = 8

    /// Whether a record counts for its task: both the task and the session are
    /// here, and no other device moved the session to another task.
    func isReadable(_ snapshot: LedgerSegmentSnapshot) -> Bool {
        existingTaskIDs.contains(snapshot.taskID) && taskIDBySessionID[snapshot.sessionID] == snapshot.taskID
    }

    var readableSnapshots: [LedgerSegmentSnapshot] {
        segmentSnapshotByID.values.filter(isReadable)
    }

    func readableSnapshots(forTaskID taskID: UUID) -> [LedgerSegmentSnapshot] {
        (segmentIDsByTaskID[taskID] ?? []).compactMap { segmentSnapshotByID[$0] }.filter(isReadable)
    }

    /// The readable records that overlap `interval`, with open and future-ended
    /// ones clipped at `now`; all tasks when `taskIDs` is nil.
    func segments(overlapping interval: DateInterval, taskIDs: Set<UUID>? = nil, now: Date) -> [TimeSegment] {
        let snapshots = taskIDs.map { $0.flatMap(readableSnapshots(forTaskID:)) } ?? readableSnapshots
        return models(of: snapshots.filter { $0.overlaps(interval, at: now) })
    }

    func segments(forTaskIDs taskIDs: Set<UUID>) -> [TimeSegment] {
        models(of: taskIDs.flatMap(readableSnapshots(forTaskID:)))
    }

    /// Snapshots carry the indexed values; the live model still decides
    /// visibility so an in-context soft delete hides the row immediately.
    private func models(of snapshots: [LedgerSegmentSnapshot]) -> [TimeSegment] {
        snapshots.compactMap { segmentByID[$0.id] }.filter { $0.deletedAt == nil }
    }
}
