import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    /// Continues a timer that was stopped moments ago. A new segment and session
    /// replace the old ones: their new identity keeps a late stop command or a
    /// dismissed Live Activity of the old ones from affecting them, and so does
    /// a change of the old record on another device.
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
            now.timeIntervalSince(previousEnd) < TimerRapidRestartPolicy.maximumGap,
            TimerRapidRestartPolicy.supportsCoalescing(previous.source),
            TimerRapidRestartPolicy.supportsCoalescing(source),
            let previousSession = try session(id: previous.sessionID),
            try segments(sessionIDs: [previousSession.id]).count == 1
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

        let session = TimeSession(
            taskID: taskID,
            source: previous.source,
            deviceID: deviceID,
            startedAt: previous.startedAt,
            titleSnapshot: previousSession.titleSnapshot
        )
        session.id = replacementID
        session.note = previousSession.note
        let segment = TimeSegment(
            sessionID: replacementID,
            taskID: taskID,
            source: previous.source,
            deviceID: deviceID,
            startedAt: previous.startedAt
        )
        segment.id = replacementID
        context.insert(session)
        context.insert(segment)
        previous.markDeleted(at: now, deviceID: deviceID)
        previousSession.markDeleted(at: now, deviceID: deviceID)
        return (segment, previous)
    }
}
