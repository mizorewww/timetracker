import Foundation
import SwiftData

/// Ledger writes that close a Pomodoro session at its business deadline rather
/// than the wall clock. Both the Pomodoro repository and general timer
/// commands (widget, Watch, deep link, ledger edit) go through these, so a
/// stop after a suspended deadline never records suspension as focus time.
nonisolated extension SwiftDataTimeTrackingRepository {
    /// The end date for a focus phase that expired at `deadline`: never before
    /// the latest live segment start, so no segment gets a negative duration.
    func pomodoroPhaseEndDate(sessionID: UUID, deadline: Date) throws -> Date {
        let latestStart = try sessionSegments(sessionID)
            .filter { $0.deletedAt == nil }
            .map(\.startedAt)
            .max()
        return max(deadline, latestStart ?? deadline)
    }

    /// Whether any segment has reached this device, deleted ones included.
    func hasSyncedSegments(sessionID: UUID) throws -> Bool {
        let targetSessionID = sessionID
        return try context.fetchCount(FetchDescriptor<TimeSegment>(
            predicate: #Predicate { $0.sessionID == targetSessionID }
        )) > 0
    }

    /// Clips every live segment that runs past `endedAt`, then closes the
    /// session at its latest segment end.
    func endPomodoroSession(_ sessionID: UUID, at endedAt: Date) throws {
        let segments = try sessionSegments(sessionID).filter { $0.deletedAt == nil }
        for segment in segments where segment.endedAt.map({ $0 > endedAt }) ?? true {
            segment.endedAt = max(segment.startedAt, endedAt)
            segment.markMutated(at: mutationDate(after: segment.updatedAt), deviceID: deviceID)
        }
        guard let session = try canonicalSessions(ids: [sessionID]).first else { return }
        let latestEnd = segments.compactMap(\.endedAt).max() ?? endedAt
        session.endedAt = max(session.startedAt, latestEnd)
        session.markMutated(at: mutationDate(after: session.updatedAt), deviceID: deviceID)
    }

    /// Tombstones the session and all of its segments, closing open ones at
    /// `endedAt` first so the tombstoned rows keep a bounded range.
    func discardPomodoroSession(_ sessionID: UUID, endedAt: Date) throws {
        let segments = try sessionSegments(sessionID)
        for segment in segments {
            segment.endedAt = max(segment.startedAt, segment.endedAt ?? endedAt)
            segment.markMutated(at: mutationDate(after: segment.updatedAt), deviceID: deviceID)
            segment.deletedAt = segment.updatedAt
        }
        guard let session = try canonicalSessions(ids: [sessionID]).first else { return }
        session.endedAt = max(session.startedAt, segments.compactMap(\.endedAt).max() ?? endedAt)
        session.markMutated(at: mutationDate(after: session.updatedAt), deviceID: deviceID)
        session.deletedAt = session.updatedAt
    }

    private func mutationDate(after updatedAt: Date) -> Date {
        PersistentLWWMutationDate.strictlyDominating(preferred: nowProvider(), observed: updatedAt)
    }

    func pomodoroSessionTrackedSeconds(_ sessionID: UUID, now: Date) throws -> Int {
        try sessionSegments(sessionID)
            .filter { $0.deletedAt == nil }
            .reduce(0) { total, segment in
                total + TrackedTimePolicy.elapsedSeconds(
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    now: now
                )
            }
    }
}
