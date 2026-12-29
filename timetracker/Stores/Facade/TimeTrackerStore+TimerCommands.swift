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
        recentlyClassifiedSegment = nil
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0)
                .start(taskID: taskID, source: source, movesToToday: movesToToday, alongside: alongside)
        }.segmentID != nil
    }

    var timerPickerMode: TimerPickerMode {
        activeSegments.isEmpty ? .start : .switchTimer
    }

    /// Until when the start of `segment` can be taken back, or nil when it cannot.
    func undoStartDeadline(for segment: TimeSegment, now: Date) -> Date? {
        guard segment.source != .pomodoro, focusRun(of: segment) == nil else { return nil }
        var start = segment.startedAt
        if TimerGoBackPolicy.canUndo(startedAt: segment.createdAt, now: now),
           (try? timeRepository?.stoppedTimer(continuedBy: segment)) != nil
        {
            start = segment.createdAt
        }
        return TimerGoBackPolicy.canUndo(startedAt: start, now: now)
            ? start.addingTimeInterval(TimerGoBackPolicy.undoWindow)
            : nil
    }

    @discardableResult
    func undoStart(segmentID: UUID, source: TimeSessionSource = .timer) throws -> UUID? {
        finishRecentlyStoppedTimer(saveDraft: true)
        recentlyClassifiedSegment = nil
        return try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).undoStart(segmentID: segmentID, source: source)
        }.segmentID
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
            if recentlyClassifiedSegment?.segmentID == stoppedID {
                recentlyClassifiedSegment = nil
            }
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
