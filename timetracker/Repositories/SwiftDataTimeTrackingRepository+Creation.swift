import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    @discardableResult
    func startTask(
        taskID: UUID,
        source: TimeSessionSource,
        segmentID: UUID? = nil,
        endedAt: Date? = nil
    ) throws -> TimeSegment {
        let now = nowProvider()
        let titleSnapshot = try trackableTaskTitle(taskID)
        let session = TimeSession(
            taskID: taskID,
            source: source,
            deviceID: deviceID,
            startedAt: now,
            titleSnapshot: titleSnapshot
        )
        session.endedAt = endedAt
        let segment = TimeSegment(
            sessionID: session.id,
            taskID: taskID,
            source: source,
            deviceID: deviceID,
            startedAt: now,
            endedAt: endedAt
        )
        if let segmentID {
            segment.id = segmentID
        }
        // An offline command arrives later than it was given.
        segment.createdAt = now
        context.insert(session)
        context.insert(segment)
        return segment
    }

    @discardableResult
    func addManualSegment(taskID: UUID, startedAt: Date, endedAt: Date, note: String?) throws -> TimeSegment {
        let now = nowProvider()
        switch TrackedTimePolicy.validateWrite(startedAt: startedAt, endedAt: endedAt, now: now) {
        case .valid:
            break
        case .invalidRange:
            throw TimeTrackingRepositoryError.invalidTimeRange
        case .futureTime:
            throw TimeTrackingRepositoryError.futureTime
        }
        let task = try SwiftDataTaskRepository(context: context, deviceID: deviceID).recordTaskRule().task(for: taskID, startingAt: startedAt)
        let taskID = task?.id ?? taskID
        let session = TimeSession(
            taskID: taskID,
            source: .manual,
            deviceID: deviceID,
            startedAt: startedAt,
            titleSnapshot: task?.title
        )
        session.endedAt = endedAt
        session.note = UserText.note(note)
        let segment = TimeSegment(
            sessionID: session.id,
            taskID: taskID,
            source: .manual,
            deviceID: deviceID,
            startedAt: startedAt,
            endedAt: endedAt
        )
        context.insert(session)
        context.insert(segment)
        return segment
    }
}
