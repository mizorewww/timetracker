import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    func updateSegment(segmentID: UUID, startedAt: Date, endedAt: Date?) throws {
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
        segment.startedAt = startedAt
        segment.endedAt = endedAt
        segment.markMutated(at: now, deviceID: deviceID)
        guard let session = try session(id: segment.sessionID) else { return }
        try updateBounds(of: session, from: segments(sessionIDs: [session.id]))
    }

    func softDeleteSegment(segmentID: UUID) throws {
        if let segment = try segment(id: segmentID) { try softDelete([segment]) }
    }

    /// A session goes with its last record.
    func softDelete(_ deleted: [TimeSegment]) throws {
        let ids = Set(deleted.map(\.id)), sessionIDs = Set(deleted.map(\.sessionID))
        let records = try Dictionary(grouping: segments(sessionIDs: sessionIDs), by: \.sessionID)
        for segment in deleted {
            segment.markDeleted(at: nowProvider(), deviceID: deviceID)
        }
        for session in try sessions(ids: sessionIDs) {
            let remaining = (records[session.id] ?? []).filter { ids.contains($0.id) == false }
            guard let first = remaining.first else {
                session.markDeleted(at: nowProvider(), deviceID: deviceID)
                continue
            }
            session.taskID = first.taskID
            updateBounds(of: session, from: remaining)
        }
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

    /// A session starts with the first of its records and ends with the last,
    /// and not while one runs. Nil without any.
    func bounds(of records: [TimeSegment]) -> (startedAt: Date, endedAt: Date?)? {
        guard let start = records.map(\.startedAt).min() else { return nil }
        let end = records.compactMap(\.endedAt).max().map { max(start, $0) }
        return (start, records.contains { $0.endedAt == nil } ? nil : end)
    }

    func updateBounds(of session: TimeSession, from records: [TimeSegment]) {
        session.startedAt = bounds(of: records)?.startedAt ?? session.startedAt
        updateEnd(of: session, from: records)
    }

    /// Without any records it ends at `fallback`, or now.
    func updateEnd(of session: TimeSession, from records: [TimeSegment], fallback: Date? = nil) {
        let now = nowProvider()
        session.endedAt = if let bounds = bounds(of: records) { bounds.endedAt.map { max(session.startedAt, $0) } } else { max(session.startedAt, fallback ?? now) }
        session.markMutated(at: now, deviceID: deviceID)
    }

    private func segment(id: UUID) throws -> TimeSegment? {
        try segments(ids: [id]).first
    }

    func session(id: UUID) throws -> TimeSession? {
        try sessions(ids: [id]).first
    }
}
