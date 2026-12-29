import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func startTask(_ task: TaskNode, movesToToday: Bool = false, alongside: Bool = false) throws -> Bool {
        let didStart = try startTask(taskID: task.id, movesToToday: movesToToday, alongside: alongside)
        if didStart {
            selectTask(task.id, revealInToday: false)
        }
        return didStart
    }

    @discardableResult
    func startTask(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false,
        alongside: Bool = false
    ) throws -> Bool {
        finishRecentlyStoppedTimer(saveDraft: true)
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0)
                .start(taskID: taskID, source: source, movesToToday: movesToToday, alongside: alongside)
        }.segmentID != nil
    }

    var timerPickerMode: TimerPickerMode {
        activeSegments.isEmpty ? .start : .switchTimer
    }

    /// The latest undoable timer start or stop as of `now`, and when it occurred.
    func latestTimerChange(at now: Date) -> (change: TimerChange, date: Date)? {
        try? timeRepository?.latestTimerChange(at: now)
    }

    /// Whether `change` is still the latest one and can be undone.
    func isLatestTimerChange(_ change: TimerChange, at now: Date) -> Bool {
        guard let latest = latestTimerChange(at: now) else { return false }
        return (try? timeRepository?.current(change)) == latest.change
    }

    /// Whether `recorded` resolves to the same change as `target` after any coalesced restart.
    func matchesTimerChange(_ recorded: TimerChange, target: TimerChange) -> Bool {
        recorded == target
            || (try? timeRepository?.current(recorded)) == (try? timeRepository?.current(target))
    }

    @discardableResult
    func undoTimerChange(_ change: TimerChange, source: TimeSessionSource = .timer) throws -> LedgerCommandResult {
        finishRecentlyStoppedTimer(saveDraft: true)
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).undo(change, source: source)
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
        finishRecentlyStoppedTimer(saveDraft: true)
        guard let segment = ledgerDomainStore.segment(for: segmentID) else { return }
        lastStop = (segment.taskID, Date())
        guard activeSegments.isEmpty else { return }
        let display = display(for: segment)
        let initialNote = UserText.note(ledgerDomainStore.session(for: segment.sessionID)?.note) ?? ""
        recentlyStoppedDraftNote = initialNote
        recentlyStoppedTimer = RecentlyStoppedTimer(
            segmentID: segment.id,
            taskID: segment.taskID,
            title: display.title,
            iconName: display.visual.symbolName,
            colorHex: display.visual.colorHex,
            stoppedAt: segment.endedAt ?? Date(),
            initialNote: initialNote
        )
    }

    /// Ends the in-memory post-stop prompt. When `saveDraft` is true, any typed
    /// text differing from the segment's initial note is written to `session.note`.
    func finishRecentlyStoppedTimer(saveDraft: Bool) {
        guard let stopped = recentlyStoppedTimer else { return }
        let draft = recentlyStoppedDraftNote
        recentlyStoppedTimer = nil
        recentlyStoppedDraftNote = ""
        guard saveDraft,
              UserText.note(draft) != UserText.note(stopped.initialNote)
        else {
            return
        }
        do {
            try setSegmentNote(stopped.segmentID, note: draft)
        } catch {
            logUnpresentedFailure("Post-stop note save", error)
        }
    }
}
