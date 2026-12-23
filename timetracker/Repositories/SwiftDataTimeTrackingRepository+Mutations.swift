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
        let session = try session(id: segment.sessionID)
        let records = try segments(sessionIDs: [segment.sessionID])
        if records.contains(where: { $0.taskID != taskID }) || session.map({ $0.taskID != taskID }) == true {
            let title = try trackableTaskTitle(taskID)
            session?.titleSnapshot = title
        }

        for record in records where record.id == segment.id || record.taskID != taskID {
            record.taskID = taskID
            record.markMutated(at: now, deviceID: deviceID)
        }
        segment.startedAt = startedAt
        segment.endedAt = endedAt

        guard let session else { return }
        session.taskID = taskID
        session.note = UserText.note(note)
        session.startedAt = records.map(\.startedAt).min() ?? startedAt
        updateEnd(of: session, from: records)
    }

    func softDeleteSegment(segmentID: UUID) throws {
        guard let segment = try segment(id: segmentID) else { return }
        let session = try session(id: segment.sessionID)
        let remaining = try segments(sessionIDs: [segment.sessionID]).filter { $0.id != segment.id }
        segment.markDeleted(at: nowProvider(), deviceID: deviceID)

        guard let session else { return }
        guard let first = remaining.first else {
            session.markDeleted(at: nowProvider(), deviceID: deviceID)
            return
        }
        session.taskID = first.taskID
        session.startedAt = first.startedAt
        updateEnd(of: session, from: remaining)
    }

    func stopSegment(segmentID: UUID) throws {
        guard let segment = try segment(id: segmentID), segment.endedAt == nil else { return }
        let session = try session(id: segment.sessionID)
        stop(segment)
        guard let session else { return }
        let records = try segments(sessionIDs: [session.id])
        if records.contains(where: { $0.endedAt == nil }) == false {
            updateEnd(of: session, from: records)
        }
    }

    func stopSession(sessionID: UUID) throws {
        // A session that has not synced yet must not keep its segments running.
        let session = try session(id: sessionID)
        let records = try segments(sessionIDs: [sessionID])
        records.filter { $0.endedAt == nil }.forEach(stop)
        guard let session else { return }
        updateEnd(of: session, from: records)
    }

    private func stop(_ segment: TimeSegment) {
        let now = nowProvider()
        segment.endedAt = max(now, segment.startedAt)
        segment.markMutated(at: now, deviceID: deviceID)
    }

    /// A session ends with the last of its records, and not while one runs.
    /// Without any it ends at `fallback`, or now.
    func updateEnd(of session: TimeSession, from records: [TimeSegment], fallback: Date? = nil) {
        let now = nowProvider()
        session.endedAt = records.contains { $0.endedAt == nil }
            ? nil
            : max(session.startedAt, records.compactMap(\.endedAt).max() ?? fallback ?? now)
        session.markMutated(at: now, deviceID: deviceID)
    }

    private func segment(id: UUID) throws -> TimeSegment? {
        try segments(ids: [id]).first
    }

    func session(id: UUID) throws -> TimeSession? {
        try sessions(ids: [id]).first
    }
}
