import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    func activeSegments() throws -> [TimeSegment] {
        try canonicalSegments(
            nominating: FetchDescriptor<TimeSegment>(
                predicate: #Predicate { $0.endedAt == nil }
            ),
            matching: { $0.endedAt == nil }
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

    func canonicalSegments(ids: Set<UUID>) throws -> [TimeSegment] {
        guard ids.isEmpty == false else { return [] }
        let requestedIDs = Array(ids)
        let descriptor = FetchDescriptor<TimeSegment>(
            predicate: #Predicate { requestedIDs.contains($0.id) }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    private func canonicalSegments(
        nominating descriptor: FetchDescriptor<TimeSegment>,
        matching postFilter: (TimeSegment) -> Bool
    ) throws -> [TimeSegment] {
        let candidateIDs = try Set(context.fetch(descriptor).map(\.id))
        return try canonicalSegments(ids: candidateIDs)
            .filter(postFilter)
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.oldestFirst)
    }

    func canonicalSessions(ids: Set<UUID>) throws -> [TimeSession] {
        guard ids.isEmpty == false else { return [] }
        let requestedIDs = Array(ids)
        let descriptor = FetchDescriptor<TimeSession>(
            predicate: #Predicate { requestedIDs.contains($0.id) }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    /// The task a segment counts for. Another device may have moved its session
    /// to another task, or deleted it, before it knew of this segment. Nothing
    /// shows the segment then. A session that has not synced yet says nothing.
    func recordedTaskID(of segment: TimeSegment) throws -> UUID? {
        let sessionID = segment.sessionID
        let stored = try context.fetch(
            FetchDescriptor<TimeSession>(predicate: #Predicate { $0.id == sessionID })
        ).latestByID()[sessionID]
        guard let stored else { return segment.taskID }
        return stored.deletedAt == nil ? stored.taskID : nil
    }

    func trackableTaskTitle(_ taskID: UUID) throws -> String {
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
