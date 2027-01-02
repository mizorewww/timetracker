import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func startTask(_ task: TaskNode, onItsDay: Bool = false, alongside: Bool = false) throws -> Bool {
        let didStart = try startTask(taskID: task.id, onItsDay: onItsDay, alongside: alongside)
        if didStart {
            selectTask(task.id, revealInToday: false)
        }
        return didStart
    }

    @discardableResult
    func startTask(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        onItsDay: Bool = false,
        alongside: Bool = false
    ) throws -> Bool {
        recentlyStoppedTimer = nil
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0)
                .start(taskID: taskID, source: source, onItsDay: onItsDay, alongside: alongside)
        }.segmentID != nil
    }

    var timerPickerMode: TimerPickerMode {
        activeSegments.isEmpty ? .start : .switchTimer
    }

    /// The latest undoable timer start or stop as of `now`, and when it occurred.
    func latestTimerChange(
        at now: Date, within window: TimeInterval = TimerGoBackPolicy.undoWindow
    ) -> (change: TimerChange, date: Date)? {
        try? timeRepository?.latestTimerChange(at: now, within: window)
    }

    /// When `taskID` was stopped, if that was moments ago and is still the latest
    /// thing that happened: not undone, and nothing else started or stopped since.
    func lastStop(of taskID: UUID) -> Date? {
        guard let latest = latestTimerChange(at: Date(), within: TimerGoBackPolicy.surfaceUndoWindow),
              case let .stop(segmentID) = latest.change,
              isSameTask(ledgerDomainStore.segment(for: segmentID)?.taskID, taskID)
        else { return nil }
        return latest.date
    }

    /// Whether `recorded` resolves to the same change as `target` after any coalesced restart.
    func matchesTimerChange(_ recorded: TimerChange, target: TimerChange) -> Bool {
        recorded == target
            || (try? timeRepository?.current(recorded)) == (try? timeRepository?.current(target))
    }

    /// In the app a change can be undone for as long as it is the latest one.
    @discardableResult
    func undoTimerChange(_ change: TimerChange) throws -> LedgerCommandResult {
        recentlyStoppedTimer = nil
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).undo(change, within: .infinity)
        }
    }

    @discardableResult
    func stop(segment: TimeSegment) throws -> Bool {
        try stopTimer(segmentID: segment.id)
    }

    @discardableResult
    func stopTimer(
        segmentID: UUID? = nil,
        taskID: UUID? = nil
    ) throws -> Bool {
        let result = try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).stop(segmentID: segmentID, taskID: taskID)
        }
        if let stoppedID = result.segmentID {
            recordRecentlyStopped(segmentID: stoppedID)
            return true
        }
        return false
    }

    func recordRecentlyStopped(segmentID: UUID) {
        guard let segment = ledgerDomainStore.segment(for: segmentID) else { return }
        let stopped = RecentlyStoppedTimer(segmentID: segment.id, stoppedAt: segment.endedAt ?? Date())
        recentlyStoppedTimer = stopped.isOver ? nil : stopped
    }
}
