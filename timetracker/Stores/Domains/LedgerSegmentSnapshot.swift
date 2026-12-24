import Foundation

/// The values of a record. A `TimeSegment` is edited in place, so only a copy
/// can tell that it changed, and SwiftData is slow to read a whole history from.
struct LedgerSegmentSnapshot: Equatable {
    let id: UUID
    let sessionID: UUID
    let taskID: UUID
    let startedAt: Date
    let endedAt: Date?

    init(_ segment: TimeSegment) {
        id = segment.id
        sessionID = segment.sessionID
        taskID = segment.taskID
        startedAt = segment.startedAt
        endedAt = segment.endedAt
    }

    func elapsedSeconds(at now: Date) -> Int {
        TrackedTimePolicy.interval(startedAt: startedAt, endedAt: endedAt, now: now)?.wholeSeconds ?? 0
    }

    func overlaps(_ interval: DateInterval, at now: Date) -> Bool {
        TrackedTimePolicy.overlaps(
            startedAt: startedAt,
            endedAt: endedAt,
            interval: interval,
            now: now
        )
    }
}
