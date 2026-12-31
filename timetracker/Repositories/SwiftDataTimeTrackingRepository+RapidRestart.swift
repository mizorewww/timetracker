import Foundation
import SwiftData

nonisolated extension SwiftDataTimeTrackingRepository {
    /// Continues a timer that was stopped moments ago, unless the time since
    /// belongs to another record. `alongside` others, those that ran beside it
    /// before and since do not count. A new segment and session
    /// replace the old ones: their new identity keeps a late stop command or a
    /// dismissed Live Activity of the old ones from affecting them, and so does
    /// a change of the old record on another device.
    func restartRecentTimer(
        of taskIDs: Set<UUID>,
        source: TimeSessionSource,
        alongside: Bool,
        segmentID: UUID? = nil,
        endedAt: Date? = nil
    ) throws -> (segment: TimeSegment, replaced: TimeSegment)? {
        let now = nowProvider()
        let recent = try segments(from: now.addingTimeInterval(-TimerRapidRestartPolicy.maximumGap), to: now)
        guard let previous = recent.filter({ taskIDs.contains($0.taskID) })
            .max(by: { ($0.endedAt ?? .distantFuture) < ($1.endedAt ?? .distantFuture) }),
            let previousEnd = previous.endedAt,
            previousEnd <= now,
            recent.allSatisfy({
                ($0.endedAt ?? .distantFuture) <= previousEnd || alongside && $0.startedAt < previousEnd
            }),
            now.timeIntervalSince(previousEnd) < TimerRapidRestartPolicy.maximumGap,
            TimerRapidRestartPolicy.supportsCoalescing(source),
            let restart = try continueSegment(previous, replacementID: segmentID, endedAt: endedAt) else { return nil }
        restart.segment.createdAt = now
        return restart
    }

    /// The stopped timer that `segment` continues after a restart moments later,
    /// as it was before: the replaced record with the same start that had ended
    /// by the time `segment` was made.
    func stoppedTimer(continuedBy segment: TimeSegment) throws -> TimeSegment? {
        // Dates may lose a fraction of a millisecond on their way through iCloud.
        let earliest = segment.startedAt.addingTimeInterval(-0.01)
        let latest = segment.startedAt.addingTimeInterval(0.01)
        let ids = try context.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate {
            $0.startedAt >= earliest && $0.startedAt <= latest && $0.deletedAt != nil
        })).map(\.id)
        func end(_ other: TimeSegment) -> Date { other.endedAt ?? .distantFuture }
        return try context.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { ids.contains($0.id) }))
            .deduplicatedByID()
            .filter { $0.deletedAt != nil && end($0) > segment.startedAt && end($0) <= segment.createdAt }
            .max { end($0) < end($1) }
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
        // Going on after another timer is no new start.
        segment.createdAt = previous.createdAt
        context.insert(session)
        context.insert(segment)
        previous.markDeleted(at: now, deviceID: deviceID)
        previousSession.markDeleted(at: now, deviceID: deviceID)
        return (segment, previous)
    }

    /// Single source of truth for the latest undoable timer start or stop at `now`.
    /// Evaluated at `now` (not live `activeSegments()`) so offline replays with past
    /// timestamps see the state that existed when the command was issued.
    func latestTimerChange(
        at now: Date, within window: TimeInterval = TimerGoBackPolicy.undoWindow
    ) throws -> (change: TimerChange, date: Date)? {
        let running = try readableSegments(segmentsRunning(at: now))
            .filter { $0.source != .manual }

        var latestStart: (segment: TimeSegment, date: Date)?
        for segment in running {
            let startDate = try effectiveStartDate(of: segment, now: now, within: window)
            if let current = latestStart {
                if DatedIdentityOrder.newestFirst((startDate, segment.id), (current.date, current.segment.id)) {
                    latestStart = (segment, startDate)
                }
            } else {
                latestStart = (segment, startDate)
            }
        }

        let latestStop = try latestReadableEndedSegment(
            before: now,
            inclusive: true,
            matching: { $0.source != .manual }
        )

        if let stop = latestStop, let stopDate = stop.endedAt,
           latestStart.map({ stopDate > $0.date }) ?? true
        {
            // Do not fall back to an earlier change if the latest one cannot be undone.
            guard TimerGoBackPolicy.canUndo(startedAt: stopDate, now: now, within: window),
                  // A focus that ran its time was not stopped.
                  try isFocusSegment(stop) == false || pomodoro.cancelledRun(sessionID: stop.sessionID, at: stopDate) != nil,
                  running.contains(where: { $0.taskID == stop.taskID }) == false,
                  try hasTask(id: stop.taskID)
            else {
                return nil
            }
            return (.stop(segmentID: stop.id), stopDate)
        }

        guard let start = latestStart,
              TimerGoBackPolicy.canUndo(startedAt: start.date, now: now, within: window),
              try canUndoStart(of: start.segment, at: now)
        else {
            return nil
        }
        return (.start(segmentID: start.segment.id), start.date)
    }

    /// Follows the rapid-restart replacement chain to the segment ID that
    /// currently stands for `segmentID`, or returns `segmentID` if never replaced.
    func currentSegmentID(_ segmentID: UUID) throws -> UUID {
        var id = segmentID
        while true {
            let next = TimerRapidRestartPolicy.replacementSegmentID(predecessorSegmentID: id)
            guard try hasAnySegment(id: next) else { return id }
            id = next
        }
    }

    /// The same change under the record that stands for it now: resuming a timer
    /// replaces its record, and that must not hide what was done to it before.
    func current(_ change: TimerChange) throws -> TimerChange {
        let id = try currentSegmentID(change.segmentID)
        return switch change {
        case .start: .start(segmentID: id)
        case .stop: .stop(segmentID: id)
        }
    }

    /// The start of a focus takes its run along, but not of a later round: the break before it is not kept.
    private func canUndoStart(of segment: TimeSegment, at now: Date) throws -> Bool {
        guard try isFocusSegment(segment) else { return true }
        guard let run = try pomodoro.openRuns(sessionID: segment.sessionID).first, let deadline = run.phaseDeadline else { return false }
        return run.completedFocusRounds == 0 && deadline > now
    }

    func isFocusSegment(_ segment: TimeSegment) throws -> Bool {
        if segment.source == .pomodoro { return true }
        return try pomodoro.openRuns(sessionID: segment.sessionID).isEmpty == false
    }

    private var pomodoro: SwiftDataPomodoroRepository {
        SwiftDataPomodoroRepository(context: context, timeRepository: self, deviceID: deviceID, nowProvider: nowProvider)
    }

    private func effectiveStartDate(of segment: TimeSegment, now: Date, within window: TimeInterval) throws -> Date {
        if TimerGoBackPolicy.canUndo(startedAt: segment.createdAt, now: now, within: window),
           try stoppedTimer(continuedBy: segment) != nil
        {
            return segment.createdAt
        }
        return segment.startedAt
    }
}
