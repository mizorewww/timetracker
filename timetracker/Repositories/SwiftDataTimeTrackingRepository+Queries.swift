import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    /// Running segments, newest-started first.
    func activeSegments() throws -> [TimeSegment] {
        try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { $0.endedAt == nil }
            ),
            matching: { $0.endedAt == nil },
            order: DatedIdentityOrder.newestFirst
        )
    }

    func sessions() throws -> [TimeSession] {
        try context.fetch(FetchDescriptor<TimeSession>())
            .visibleDeduplicatedByID()
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.newestFirst)
    }

    func sessions(ids: Set<UUID>) throws -> [TimeSession] {
        guard ids.isEmpty == false else { return [] }
        let sessionIDs = Array(ids)
        let descriptor = FetchDescriptor<TimeSession>(
            predicate: #Predicate { sessionIDs.contains($0.id) }
        )
        return try context.fetch(descriptor)
            .visibleDeduplicatedByID()
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.newestFirst)
    }

    func segments(ids: Set<UUID>) throws -> [TimeSegment] {
        try canonicalSegments(ids: ids).sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.oldestFirst)
    }

    func segments(sessionIDs: Set<UUID>) throws -> [TimeSegment] {
        guard sessionIDs.isEmpty == false else { return [] }
        let requestedSessionIDs = Array(sessionIDs)
        return try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { requestedSessionIDs.contains($0.sessionID) }
            ),
            matching: { sessionIDs.contains($0.sessionID) }
        )
    }

    func segments(from: Date, to: Date) throws -> [TimeSegment] {
        try segments(from: from, to: to, now: nowProvider())
    }

    func segments(from: Date, to: Date, now: Date) throws -> [TimeSegment] {
        guard to > from else { return [] }
        let upperBound = to
        let lowerBound = from
        let activeSegmentEnd = min(now, upperBound)
        return try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate {
                    $0.startedAt < upperBound &&
                        ($0.endedAt ?? activeSegmentEnd) > lowerBound
                }
            ),
            matching: { segment in
                TrackedTimePolicy.overlaps(
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    interval: DateInterval(start: lowerBound, end: upperBound),
                    now: now
                )
            }
        )
    }

    func allSegments() throws -> [TimeSegment] {
        try context.fetch(FetchDescriptor<TimeSegment>())
            .visibleDeduplicatedByID()
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.oldestFirst)
    }

    /// Filters `segments` to those whose task exists (or is unassigned) and
    /// whose owning session exists and agrees on `taskID`, preserving input order.
    static func readableSegments(
        _ segments: [TimeSegment],
        sessions: [TimeSession],
        storedTaskIDs: some Sequence<UUID>
    ) -> [TimeSegment] {
        guard segments.isEmpty == false else { return [] }
        let existingTaskIDs = TimeSession.readableTaskIDs(storedTaskIDs: storedTaskIDs)
        var taskIDBySessionID: [UUID: UUID] = [:]
        for session in sessions where existingTaskIDs.contains(session.taskID) {
            taskIDBySessionID[session.id] = session.taskID
        }
        return segments.filter {
            existingTaskIDs.contains($0.taskID) && taskIDBySessionID[$0.sessionID] == $0.taskID
        }
    }

    func readableSegments(_ segments: [TimeSegment]) throws -> [TimeSegment] {
        guard segments.isEmpty == false else { return [] }
        let sessions = try sessions(ids: Set(segments.map(\.sessionID)))
        return try Self.readableSegments(
            segments,
            sessions: sessions,
            storedTaskIDs: allStoredTaskIDs()
        )
    }

    /// Whether any segment with `id` exists in storage, including tombstones.
    func hasAnySegment(id: UUID) throws -> Bool {
        let targetID = id
        return try context.fetchCount(
            FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.id == targetID })
        ) > 0
    }

    func segmentsStarted(at date: Date) throws -> [TimeSegment] {
        try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { $0.startedAt == date }
            ),
            matching: { $0.startedAt == date }
        )
    }

    func segmentsEnded(at date: Date) throws -> [TimeSegment] {
        let target: Date? = date
        return try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { $0.endedAt == target }
            ),
            matching: { $0.endedAt == date }
        )
    }

    /// Resolves `segmentID`, or when absent and `fallbackTaskID` is given,
    /// falls back to the newest readable segment of that task running at `date`.
    func resolveReadableSegment(
        id segmentID: UUID,
        fallbackTaskID: UUID? = nil,
        at date: Date
    ) throws -> TimeSegment? {
        if let direct = try readableSegments(segments(ids: [segmentID])).first {
            return direct
        }
        guard let fallbackTaskID else { return nil }
        return try readableSegments(segmentsRunning(at: date))
            .first { $0.taskID == fallbackTaskID }
    }

    /// Latest readable segment that ended before `date` (or at/before `date`
    /// when `inclusive`), scanning in bounded batches rather than loading all history.
    func latestReadableEndedSegment(
        before date: Date,
        inclusive: Bool = false,
        matching accept: (TimeSegment) throws -> Bool = { _ in true }
    ) throws -> TimeSegment? {
        let fallback = Date.distantFuture
        let descriptor = FetchDescriptor<TimeSegment>(
            predicate: #Predicate {
                $0.deletedAt == nil && $0.endedAt != nil && ($0.endedAt ?? fallback) <= date
            },
            sortBy: [
                SortDescriptor(\TimeSegment.endedAt, order: .reverse),
                SortDescriptor(\TimeSegment.startedAt, order: .reverse),
                SortDescriptor(\TimeSegment.id, order: .forward),
            ]
        )
        return try firstReadableSegment(
            descriptor: descriptor,
            matching: { segment in
                guard let end = segment.endedAt else { return false }
                return inclusive ? end <= date : end < date
            },
            sort: { Self.endedLater(($0.endedAt ?? .distantPast, $0.startOrderKey), ($1.endedAt ?? .distantPast, $1.startOrderKey)) },
            accept: accept
        )
    }

    /// The previous timer to resume: the latest readable segment that ended at
    /// or before `date` and that `canResume` allows.
    func previousTrackableEndedSegment(
        before date: Date,
        excludingTaskIDs: Set<UUID>,
        catalog: TrackableTaskCatalog
    ) throws -> TimeSegment? {
        let trackableTaskIDs = Set(catalog.trackableTasks.map(\.id))
        return try latestReadableEndedSegment(before: date, inclusive: true) {
            Self.canResume($0.taskID, running: excludingTaskIDs, trackable: trackableTaskIDs, recurrence: catalog.recurrence)
        }
    }

    /// Whether an ended timer can be the previous one. One of an earlier day
    /// cannot while its repeating task runs: it would start what is running.
    static func canResume(_ taskID: UUID, running: Set<UUID>, trackable: Set<UUID>, recurrence: TaskRecurrenceFacts) -> Bool {
        guard taskID == TimeSession.unassignedTaskID || trackable.contains(taskID) else { return false }
        let repeatingTaskID = recurrence.repeatingTaskID(for: taskID)
        return running.contains { recurrence.repeatingTaskID(for: $0) == repeatingTaskID } == false
    }

    static func endedLater(
        _ lhs: (endedAt: Date, start: (Date, UUID)),
        _ rhs: (endedAt: Date, start: (Date, UUID))
    ) -> Bool {
        lhs.endedAt == rhs.endedAt ? DatedIdentityOrder.newestFirst(lhs.start, rhs.start) : lhs.endedAt > rhs.endedAt
    }

    /// Earliest readable segment that started strictly after `date` (and at or
    /// before `ceiling` when given), scanning in bounded batches.
    func earliestReadableStartedSegment(
        after date: Date,
        upTo ceiling: Date? = nil,
        matching accept: (TimeSegment) throws -> Bool = { _ in true }
    ) throws -> TimeSegment? {
        if let ceiling, ceiling <= date { return nil }
        let upper = ceiling ?? Date.distantFuture
        return try firstReadableSegment(
            descriptor: FetchDescriptor<TimeSegment>(
                predicate: #Predicate {
                    $0.deletedAt == nil && $0.startedAt > date && $0.startedAt <= upper
                },
                sortBy: [
                    SortDescriptor(\.startedAt, order: .forward),
                    SortDescriptor(\.id, order: .forward),
                ]
            ),
            matching: { $0.startedAt > date && $0.startedAt <= upper },
            sort: { DatedIdentityOrder.oldestFirst($0.startOrderKey, $1.startOrderKey) },
            accept: accept
        )
    }

    func hasOtherSegmentStarted(at date: Date, excluding segmentID: UUID) throws -> Bool {
        try segmentsStarted(at: date).contains { $0.id != segmentID }
    }

    /// Visible segments running at `date`, newest-started first.
    func segmentsRunning(at date: Date) throws -> [TimeSegment] {
        let openEnd = Date.distantFuture
        return try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate {
                    $0.startedAt <= date && ($0.endedAt ?? openEnd) > date
                }
            ),
            matching: { segment in
                segment.startedAt <= date && (segment.endedAt == nil || segment.endedAt! > date)
            },
            order: DatedIdentityOrder.newestFirst
        )
    }

    func allStoredTaskIDs() throws -> [UUID] {
        var descriptor = FetchDescriptor<TaskNode>()
        descriptor.propertiesToFetch = [\.id]
        return try context.fetch(descriptor).map(\.id)
    }

    private func firstReadableSegment(
        descriptor base: FetchDescriptor<TimeSegment>,
        batchSize: Int = 32,
        matching postFilter: (TimeSegment) -> Bool,
        sort: (TimeSegment, TimeSegment) -> Bool,
        accept: (TimeSegment) throws -> Bool = { _ in true }
    ) throws -> TimeSegment? {
        var offset = 0
        var seenIDs = Set<UUID>()
        while true {
            var page = base
            page.fetchLimit = batchSize
            page.fetchOffset = offset
            let nominated = try context.fetch(page)
            guard nominated.isEmpty == false else { return nil }
            let newIDs = Set(nominated.map(\.id)).subtracting(seenIDs)
            seenIDs.formUnion(newIDs)
            if newIDs.isEmpty == false {
                let candidates = try canonicalSegments(ids: newIDs)
                    .filter(postFilter)
                    .sorted(by: sort)
                let readable = try readableSegments(candidates)
                for segment in readable where try accept(segment) {
                    return segment
                }
            }
            if nominated.count < batchSize { return nil }
            offset += nominated.count
        }
    }

    private func canonicalSegments(ids: Set<UUID>) throws -> [TimeSegment] {
        guard ids.isEmpty == false else { return [] }
        let requestedIDs = Array(ids)
        let descriptor = FetchDescriptor<TimeSegment>(
            predicate: #Predicate { requestedIDs.contains($0.id) }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    private func canonicalSegments(
        nominating descriptor: FetchDescriptor<TimeSegment>,
        matching postFilter: (TimeSegment) -> Bool,
        order: ((Date, UUID), (Date, UUID)) -> Bool = DatedIdentityOrder.oldestFirst
    ) throws -> [TimeSegment] {
        let candidateIDs = try Set(context.fetch(descriptor).map(\.id))
        return try canonicalSegments(ids: candidateIDs)
            .filter(postFilter)
            .sorted(byKey: \.startOrderKey, by: order)
    }

    func isTrackableTask(id taskID: UUID) throws -> Bool {
        if taskID == TimeSession.unassignedTaskID { return true }
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        return try taskRepository.directWorkTask(id: taskID) != nil
    }

    func trackableTaskTitle(_ taskID: UUID) throws -> String? {
        if taskID == TimeSession.unassignedTaskID {
            return nil
        }
        let taskRepository = SwiftDataTaskRepository(
            context: context,
            deviceID: deviceID
        )
        guard let task = try taskRepository.directWorkTask(id: taskID) else {
            throw try TimeTrackingRepositoryError.taskUnavailable(taskRepository.trackingObstacle(id: taskID))
        }
        return task.title
    }
}
