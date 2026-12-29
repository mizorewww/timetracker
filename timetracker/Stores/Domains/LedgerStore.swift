import Foundation

/// In-memory ledger read model: every visible segment keyed by ID plus a
/// per-task bucket. Range reads scan the immutable value snapshots, which keeps
/// open and future-ended records correct without any day-bucket bookkeeping.
struct LedgerStore {
    private(set) var activeSegments: [TimeSegment] = []
    /// Every stored task (deleted ones too) plus `TimeSession.unassignedTaskID`.
    var existingTaskIDs: Set<UUID> = TimeSession.readableTaskIDs(storedTaskIDs: [])
    private(set) var segmentByID: [UUID: TimeSegment] = [:]
    /// Value copies of `segmentByID`: SwiftData edits models in place, so the
    /// snapshot tells what changed, and it is much cheaper to read.
    private(set) var segmentSnapshotByID: [UUID: LedgerSegmentSnapshot] = [:]
    private(set) var segmentIDsByTaskID: [UUID: Set<UUID>] = [:]
    private var sessionByID: [UUID: TimeSession] = [:]
    private(set) var taskIDBySessionID: [UUID: UUID] = [:]
    private(set) var hasLoadedHistory = false
    /// Segments that are open or ended after `recentWindowStart` (the start of
    /// the last visible day), so a visible refresh re-reads only this small
    /// set instead of scanning the whole history for leavers.
    private var recentSegmentIDs = Set<UUID>()
    private var recentWindowStart = Date.distantPast

    mutating func refresh(repository: SwiftDataTimeTrackingRepository, now: Date = Date(), calendar: Calendar = .current) throws {
        activeSegments = try repository.activeSegments()
        let today = calendar.dateInterval(of: .day, for: now) ?? DateInterval(start: now, duration: 24 * 60 * 60)
        recentWindowStart = today.start
        try refreshHistory(repository: repository)
    }

    /// Returns whether a record is not as it was.
    @discardableResult
    mutating func refreshVisible(
        repository: SwiftDataTimeTrackingRepository, now: Date = Date(), calendar: Calendar = .current
    ) throws -> Bool {
        let refreshedActive = try repository.activeSegments()
        let today = calendar.dateInterval(of: .day, for: now) ?? DateInterval(start: now, duration: 24 * 60 * 60)
        let refreshedToday = try repository.segments(from: today.start, to: today.end, now: now)
        let visibleFetched = uniqueSegments(refreshedActive + refreshedToday)
        moveRecentWindow(to: today.start)
        // A previously active segment can close outside today's interval (for
        // example, startup reconciliation just after midnight). Re-fetch every
        // impacted identity so the index receives that terminal version
        // instead of retaining the old active object or deleting it.
        let impactedIDs = recentSegmentIDs.union(visibleFetched.map(\.id))
        let fetched = try uniqueSegments(
            visibleFetched + (repository.segments(ids: impactedIDs))
        )
        let impactedSessionIDs = Set(
            impactedIDs.compactMap { segmentSnapshotByID[$0]?.sessionID }
        ).union(fetched.map(\.sessionID))

        let didChange = replaceSegments(ids: impactedIDs, with: fetched)
        if impactedSessionIDs.isEmpty == false {
            try replaceSessions(ids: impactedSessionIDs, with: repository.sessions(ids: impactedSessionIDs))
        }
        activeSegments = refreshedActive
        return didChange
    }

    private mutating func refreshHistory(repository: SwiftDataTimeTrackingRepository) throws {
        try rebuildSegmentIndexes(segments: repository.allSegments())
        try replaceSessions(ids: Set(sessionByID.keys), with: repository.sessions())
        hasLoadedHistory = true
    }

    mutating func refreshHistoryRanges(
        repository: SwiftDataTimeTrackingRepository,
        ranges: [StoreInvalidationRange],
        now: Date = Date()
    ) throws {
        let intervals = ranges.compactMap { range -> DateInterval? in
            guard range.end > range.start else { return nil }
            return DateInterval(start: range.start, end: range.end)
        }
        guard intervals.isEmpty == false, hasLoadedHistory else {
            try refreshHistory(repository: repository)
            return
        }

        let existingImpactedSnapshots = segmentSnapshotByID.values.filter { snapshot in
            intervals.contains { snapshot.overlaps($0, at: now) }
        }
        var fetchedSegments: [TimeSegment] = []
        for interval in intervals {
            fetchedSegments += try repository.segments(from: interval.start, to: interval.end, now: now)
        }
        fetchedSegments = uniqueSegments(fetchedSegments)

        let impactedSessionIDs = Set(existingImpactedSnapshots.map(\.sessionID))
            .union(fetchedSegments.map(\.sessionID))
        replaceSegments(
            ids: Set(existingImpactedSnapshots.map(\.id)).union(fetchedSegments.map(\.id)),
            with: fetchedSegments
        )

        if impactedSessionIDs.isEmpty == false {
            try replaceSessions(ids: impactedSessionIDs, with: repository.sessions(ids: impactedSessionIDs))
        }
    }

    func segment(for id: UUID) -> TimeSegment? {
        segmentByID[id]
    }

    func session(for id: UUID) -> TimeSession? {
        sessionByID[id]
    }

    func sessions(for ids: Set<UUID>) -> [TimeSession] {
        ids.compactMap { sessionByID[$0] }
    }

    private mutating func replaceSessions(ids: Set<UUID>, with sessions: [TimeSession]) {
        for id in ids {
            sessionByID[id] = nil
            taskIDBySessionID[id] = nil
        }
        for session in sessions {
            sessionByID[session.id] = session
            taskIDBySessionID[session.id] = session.taskID
        }
    }

    private static func isRecent(_ snapshot: LedgerSegmentSnapshot, windowStart: Date) -> Bool {
        snapshot.endedAt.map { $0 > windowStart } ?? true
    }

    private mutating func moveRecentWindow(to windowStart: Date) {
        guard windowStart != recentWindowStart else { return }
        let movedForward = windowStart > recentWindowStart
        recentWindowStart = windowStart
        // Moving forward only drops members; a backward clock change must
        // rescan the index for segments the narrower window had excluded.
        let candidates = movedForward
            ? recentSegmentIDs.compactMap { segmentSnapshotByID[$0] }
            : Array(segmentSnapshotByID.values)
        recentSegmentIDs = Set(
            candidates.filter { Self.isRecent($0, windowStart: windowStart) }.map(\.id)
        )
    }

    private mutating func rebuildSegmentIndexes(segments: [TimeSegment]) {
        // The repository already resolves LWW and hides tombstones.
        segmentByID = segments.reduce(into: [:]) { $0[$1.id] = $1 }
        segmentSnapshotByID = segmentByID.mapValues { LedgerSegmentSnapshot($0) }
        segmentIDsByTaskID = Dictionary(grouping: segmentSnapshotByID.values, by: \.taskID)
            .mapValues { Set($0.map(\.id)) }
        let windowStart = recentWindowStart
        recentSegmentIDs = Set(
            segmentSnapshotByID.values
                .filter { Self.isRecent($0, windowStart: windowStart) }
                .map(\.id)
        )
    }

    @discardableResult
    private mutating func replaceSegments(ids: Set<UUID>, with fetchedSegments: [TimeSegment]) -> Bool {
        var didChange = false
        let fetchedByID = fetchedSegments.reduce(into: [UUID: TimeSegment]()) {
            $0[$1.id] = $1
        }

        for id in ids {
            let before = segmentSnapshotByID[id]
            let afterModel = fetchedByID[id]
            let after = afterModel.map { LedgerSegmentSnapshot($0) }
            didChange = didChange || before != after

            if let before, before.taskID != after?.taskID {
                segmentIDsByTaskID[before.taskID]?.remove(id)
                if segmentIDsByTaskID[before.taskID]?.isEmpty == true {
                    segmentIDsByTaskID.removeValue(forKey: before.taskID)
                }
            }
            if let afterModel, let after {
                segmentByID[id] = afterModel
                segmentSnapshotByID[id] = after
                segmentIDsByTaskID[after.taskID, default: []].insert(id)
            } else {
                segmentByID.removeValue(forKey: id)
                segmentSnapshotByID.removeValue(forKey: id)
            }
            if let after, Self.isRecent(after, windowStart: recentWindowStart) {
                recentSegmentIDs.insert(id)
            } else {
                recentSegmentIDs.remove(id)
            }
        }

        return didChange
    }

    private func uniqueSegments(_ segments: [TimeSegment]) -> [TimeSegment] {
        segments.deduplicatedByID().filter { $0.deletedAt == nil }
    }
}
