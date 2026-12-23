import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    /// Continues a timer that was stopped moments ago. A new segment replaces it
    /// in the same session: its new identity keeps a late stop command or a
    /// dismissed Live Activity of the old one from affecting it, and the
    /// tombstone keeps iCloud from reviving the old one.
    func restartRecentTimer(
        taskID: UUID,
        source: TimeSessionSource
    ) throws -> (segment: TimeSegment, replaced: TimeSegment)? {
        let now = nowProvider()
        let recent = try segments(from: now.addingTimeInterval(-TimerRapidRestartPolicy.maximumGap), to: now)
        guard let previous = recent.filter({ $0.taskID == taskID })
            .max(by: { ($0.endedAt ?? .distantFuture) < ($1.endedAt ?? .distantFuture) }),
            let previousEnd = previous.endedAt,
            // Nothing else was tracked in between.
            recent.allSatisfy({ ($0.endedAt ?? .distantFuture) <= previousEnd }),
            TimerRapidRestartPolicy.shouldCoalesce(
                previousTaskID: previous.taskID,
                previousSource: previous.source,
                previousStartedAt: previous.startedAt,
                previousEndedAt: previousEnd,
                nextTaskID: taskID,
                nextSource: source,
                nextStartedAt: now
            ),
            let session = try canonicalSessions(ids: [previous.sessionID]).first,
            session.taskID == taskID,
            try segments(sessionIDs: [session.id]).count == 1
        else {
            return nil
        }
        // The same restart can already have arrived from another device.
        let replacementID = TimerRapidRestartPolicy.replacementSegmentID(predecessorSegmentID: previous.id)
        guard try context.fetchCount(
            FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.id == replacementID })
        ) == 0 else {
            return nil
        }

        let mutationDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: previous.updatedAt, session.updatedAt
        )
        let segment = TimeSegment(
            sessionID: session.id,
            taskID: taskID,
            source: previous.source,
            deviceID: deviceID,
            startedAt: previous.startedAt
        )
        segment.id = replacementID
        segment.createdAt = mutationDate
        segment.updatedAt = mutationDate
        context.insert(segment)
        previous.markMutated(at: mutationDate, deviceID: deviceID)
        previous.deletedAt = mutationDate
        session.endedAt = nil
        session.markMutated(at: mutationDate, deviceID: deviceID)
        return (segment, previous)
    }
}
