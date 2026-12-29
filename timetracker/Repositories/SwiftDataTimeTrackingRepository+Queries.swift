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

    /// Earliest readable segment start in `(date, ceiling]`. Capping at wall
    /// clock `Date()` keeps a clock-skewed future record from another device
    /// from closing a normal live start.
    func earliestSegmentStart(after date: Date, upTo ceiling: Date = Date()) throws -> Date? {
        guard ceiling > date else { return nil }
        return try firstReadableSegment(
            descriptor: FetchDescriptor<TimeSegment>(
                predicate: #Predicate {
                    $0.deletedAt == nil && $0.startedAt > date && $0.startedAt <= ceiling
                },
                sortBy: [
                    SortDescriptor(\.startedAt, order: .forward),
                    SortDescriptor(\.id, order: .forward),
                ]
            ),
            matching: { $0.startedAt > date && $0.startedAt <= ceiling },
            sort: { DatedIdentityOrder.oldestFirst($0.startOrderKey, $1.startOrderKey) }
        )?.startedAt
    }

    /// Latest readable segment that ended before `date` (or at/before `date`
    /// when `inclusive`), scanning in bounded batches rather than loading all history.
    func latestReadableEndedSegment(
        before date: Date,
        inclusive: Bool = false,
        matching accept: (TimeSegment) throws -> Bool = { _ in true }
    ) throws -> TimeSegment? {
        let fallback = Date.distantFuture
        let sortBy = [
            SortDescriptor(\TimeSegment.endedAt, order: .reverse),
            SortDescriptor(\TimeSegment.startedAt, order: .reverse),
            SortDescriptor(\TimeSegment.id, order: .forward),
        ]
        let descriptor: FetchDescriptor<TimeSegment> = if inclusive {
            FetchDescriptor(
                predicate: #Predicate {
                    $0.deletedAt == nil && $0.endedAt != nil && ($0.endedAt ?? fallback) <= date
                },
                sortBy: sortBy
            )
        } else {
            FetchDescriptor(
                predicate: #Predicate {
                    $0.deletedAt == nil && $0.endedAt != nil && ($0.endedAt ?? fallback) < date
                },
                sortBy: sortBy
            )
        }
        return try firstReadableSegment(
            descriptor: descriptor,
            matching: { segment in
                guard let end = segment.endedAt else { return false }
                return inclusive ? end <= date : end < date
            },
            sort: { lhs, rhs in
                let lhsEnd = lhs.endedAt ?? .distantPast
                let rhsEnd = rhs.endedAt ?? .distantPast
                if lhsEnd != rhsEnd { return lhsEnd > rhsEnd }
                return DatedIdentityOrder.newestFirst(lhs.startOrderKey, rhs.startOrderKey)
            },
            accept: accept
        )
    }

    /// Latest readable ended segment at or before `date` whose task is trackable
    /// and not in `excludingTaskIDs` — the candidate `goBack` resumes.
    func previousTrackableEndedSegment(
        before date: Date,
        excludingTaskIDs: Set<UUID>,
        trackableTaskIDs: Set<UUID>? = nil
    ) throws -> TimeSegment? {
        try latestReadableEndedSegment(before: date, inclusive: true) { segment in
            guard excludingTaskIDs.contains(segment.taskID) == false else { return false }
            if let trackableTaskIDs {
                return segment.taskID == TimeSession.unassignedTaskID
                    || trackableTaskIDs.contains(segment.taskID)
            }
            return try isTrackableTask(id: segment.taskID)
        }
    }

    /// Earliest readable segment that started strictly after `date`, scanning in
    /// bounded batches rather than loading all history.
    func earliestReadableStartedSegment(
        after date: Date,
        matching accept: (TimeSegment) throws -> Bool = { _ in true }
    ) throws -> TimeSegment? {
        try firstReadableSegment(
            descriptor: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { $0.deletedAt == nil && $0.startedAt > date },
                sortBy: [
                    SortDescriptor(\.startedAt, order: .forward),
                    SortDescriptor(\.id, order: .forward),
                ]
            ),
            matching: { $0.startedAt > date },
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
            throw TimeTrackingRepositoryError.taskUnavailable
        }
        return task.title
    }
}
