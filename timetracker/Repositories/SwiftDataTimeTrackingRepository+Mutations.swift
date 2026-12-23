import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    func updateSegment(segmentID: UUID, taskID: UUID, startedAt: Date, endedAt: Date?, note: String?) throws {
        let now = nowProvider()
        switch TrackedTimePolicy.validateWrite(startedAt: startedAt, endedAt: endedAt, now: now) {
        case .valid:
            break
        case .invalidRange:
            throw TimeTrackingRepositoryError.invalidTimeRange
        case .futureTime:
            throw TimeTrackingRepositoryError.futureTime
        }
        guard let segment = try segment(id: segmentID) else { return }
        guard segment.endedAt == nil || endedAt != nil else {
            throw TimeTrackingRepositoryError.closedSegmentCannotReopen
        }
        let linkedSession = try session(id: segment.sessionID)
        let liveSessionSegments = try sessionSegments(segment.sessionID).filter {
            $0.deletedAt == nil
        }
        let isRebindingTask = liveSessionSegments.contains { $0.taskID != taskID } ||
            linkedSession.map { $0.taskID != taskID } == true
        let reboundTitleSnapshot: String? = if isRebindingTask {
            try trackableTaskTitle(taskID)
        } else {
            nil
        }
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: liveSessionSegments.map(\.updatedAt) +
                [linkedSession?.updatedAt].compactMap { $0 }
        )

        try context.performAtomicMutation {
            for sessionSegment in liveSessionSegments where
                sessionSegment.id == segment.id || sessionSegment.taskID != taskID
            {
                sessionSegment.taskID = taskID
                sessionSegment.updatedAt = mutationDate
                sessionSegment.deviceID = deviceID
            }
            segment.startedAt = startedAt
            segment.endedAt = endedAt

            if let linkedSession {
                linkedSession.taskID = taskID
                if let reboundTitleSnapshot {
                    linkedSession.titleSnapshot = reboundTitleSnapshot
                }
                linkedSession.startedAt = liveSessionSegments.map(\.startedAt).min() ?? startedAt
                linkedSession.endedAt = liveSessionSegments.contains { $0.endedAt == nil }
                    ? nil
                    : max(
                        linkedSession.startedAt,
                        liveSessionSegments.compactMap(\.endedAt).max() ?? linkedSession.startedAt
                    )
                linkedSession.note = UserText.note(note)
                linkedSession.markMutated(
                    at: mutationDate,
                    deviceID: deviceID
                )
            }
        }
    }

    func softDeleteSegment(segmentID: UUID) throws {
        guard let segment = try segment(id: segmentID) else { return }
        let now = nowProvider()
        let linkedSession = try session(id: segment.sessionID)
        let remaining = try linkedSession.map {
            try sessionSegments($0.id).filter {
                $0.id != segment.id && $0.deletedAt == nil
            }
        } ?? []
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: [segment.updatedAt] +
                [linkedSession?.updatedAt].compactMap { $0 }
        )
        try context.performAtomicMutation {
            segment.deletedAt = mutationDate
            segment.updatedAt = mutationDate
            segment.deviceID = deviceID

            if let linkedSession {
                if remaining.isEmpty {
                    linkedSession.deletedAt = mutationDate
                } else {
                    linkedSession.taskID = remaining[0].taskID
                    linkedSession.startedAt = remaining.map(\.startedAt).min()
                        ?? linkedSession.startedAt
                    linkedSession.endedAt = remaining.contains { $0.endedAt == nil }
                        ? nil
                        : max(
                            linkedSession.startedAt,
                            remaining.compactMap(\.endedAt).max()
                                ?? linkedSession.startedAt
                        )
                }
                linkedSession.markMutated(
                    at: mutationDate,
                    deviceID: deviceID
                )
            }
        }
    }

    func stopSession(sessionID: UUID) throws {
        // A session that has not synced yet must not keep its segments running.
        let session = try session(id: sessionID)
        guard session?.deletedAt == nil else { return }
        let now = nowProvider()
        let activeSessionSegments = try activeSegments(in: sessionID)
        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: [session?.updatedAt].compactMap(\.self) +
                activeSessionSegments.map(\.updatedAt)
        )
        try context.performAtomicMutation {
            for segment in activeSessionSegments {
                segment.endedAt = max(now, segment.startedAt)
                segment.updatedAt = mutationDate
                segment.deviceID = deviceID
            }
            guard let session else { return }
            session.endedAt = try max(
                session.startedAt,
                latestEndedAt(for: sessionID) ?? now
            )
            session.markMutated(at: mutationDate, deviceID: deviceID)
        }
    }

    private func segment(id: UUID) throws -> TimeSegment? {
        try canonicalSegments(ids: [id]).first
    }

    /// Canonical segments of one session. Candidates come from the predicate,
    /// then every copy of each ID is re-fetched so LWW can pick the winner even
    /// when only a stale copy matched.
    func sessionSegments(_ sessionID: UUID) throws -> [TimeSegment] {
        let targetSessionID = sessionID
        let descriptor = FetchDescriptor<TimeSegment>(
            predicate: #Predicate { $0.sessionID == targetSessionID }
        )
        let candidateIDs = try Set(context.fetch(descriptor).map(\.id))
        return try canonicalSegments(ids: candidateIDs)
            .filter { $0.sessionID == targetSessionID }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt {
                    return lhs.startedAt < rhs.startedAt
                }
                return lhs.id < rhs.id
            }
    }

    private func activeSegments(in sessionID: UUID) throws -> [TimeSegment] {
        try sessionSegments(sessionID).filter { $0.endedAt == nil }
    }

    private func latestEndedAt(for sessionID: UUID) throws -> Date? {
        let sessionSegments = try sessionSegments(sessionID).filter { $0.deletedAt == nil }
        if sessionSegments.contains(where: { $0.endedAt == nil }) {
            return nil
        }
        return sessionSegments.compactMap(\.endedAt).max()
    }

    private func session(id: UUID) throws -> TimeSession? {
        try canonicalSessions(ids: [id]).first
    }
}
