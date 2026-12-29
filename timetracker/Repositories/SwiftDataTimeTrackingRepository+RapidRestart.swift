import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    /// Continues a timer that was stopped moments ago. A new segment and session
    /// replace the old ones: their new identity keeps a late stop command or a
    /// dismissed Live Activity of the old ones from affecting them, and so does
    /// a change of the old record on another device.
    func restartRecentTimer(
        taskID: UUID,
        source: TimeSessionSource,
        segmentID: UUID? = nil,
        endedAt: Date? = nil
    ) throws -> (segment: TimeSegment, replaced: TimeSegment)? {
        let now = nowProvider()
        let recent = try segments(from: now.addingTimeInterval(-TimerRapidRestartPolicy.maximumGap), to: now)
        guard let previous = recent.filter({ $0.taskID == taskID })
            .max(by: { ($0.endedAt ?? .distantFuture) < ($1.endedAt ?? .distantFuture) }),
            let previousEnd = previous.endedAt,
            previousEnd <= now,
            // Nothing else was tracked in between.
            recent.allSatisfy({ ($0.endedAt ?? .distantFuture) <= previousEnd }),
            now.timeIntervalSince(previousEnd) < TimerRapidRestartPolicy.maximumGap,
            TimerRapidRestartPolicy.supportsCoalescing(source)
        else {
            return nil
        }
        return try continueSegment(previous, replacementID: segmentID, endedAt: endedAt)
    }

    /// Replaces a closed single-segment ordinary timer with a new segment and
    /// session keeping its original start, note, and source.
    func continueSegment(
        _ previous: TimeSegment,
        replacementID: UUID? = nil,
        endedAt: Date? = nil
    ) throws -> (segment: TimeSegment, replaced: TimeSegment)? {
        guard TimerRapidRestartPolicy.supportsCoalescing(previous.source),
              let previousSession = try session(id: previous.sessionID),
              try segments(sessionIDs: [previousSession.id]).count == 1
        else {
            return nil
        }
        let now = nowProvider()
        // The same restart or command can already have arrived from another device.
        let newID = replacementID ?? TimerRapidRestartPolicy.replacementSegmentID(predecessorSegmentID: previous.id)
        guard try hasAnySegment(id: newID) == false else {
            return nil
        }

        let session = TimeSession(
            taskID: previous.taskID,
            source: previous.source,
            deviceID: deviceID,
            startedAt: previous.startedAt,
            titleSnapshot: previousSession.titleSnapshot
        )
        session.id = newID
        session.endedAt = endedAt
        session.note = previousSession.note
        let segment = TimeSegment(
            sessionID: newID,
            taskID: previous.taskID,
            source: previous.source,
            deviceID: deviceID,
            startedAt: previous.startedAt,
            endedAt: endedAt
        )
        segment.id = newID
        context.insert(session)
        context.insert(segment)
        previous.markDeleted(at: now, deviceID: deviceID)
        previousSession.markDeleted(at: now, deviceID: deviceID)
        return (segment, previous)
    }
}
