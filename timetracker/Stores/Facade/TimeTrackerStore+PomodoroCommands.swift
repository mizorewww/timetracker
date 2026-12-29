import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Starts with the plan chosen on the Focus page. The task stays the choice
    /// there after the session, whatever is opened meanwhile.
    func startPomodoro(taskID: UUID) throws {
        finishRecentlyStoppedTimer(saveDraft: true)
        let plan = focusPlan
        chooseFocusTask(taskID)
        try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).start(
                taskID: taskID,
                focusSeconds: plan.focusSeconds,
                breakSeconds: plan.shortBreakSeconds,
                longBreakSeconds: plan.longBreakSeconds,
                targetRounds: plan.rounds
            )
        }
    }

    /// Returns false when the run had already left that break.
    @discardableResult
    func resumeActivePomodoroAfterBreak(phase: PomodoroPhaseToken) throws -> Bool {
        finishRecentlyStoppedTimer(saveDraft: true)
        return try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).resume(phase: phase)
        }.segmentID != nil
    }

    /// Returns false when the run had already left that phase.
    @discardableResult
    func cancelActivePomodoro(phase: PomodoroPhaseToken) throws -> Bool {
        let focusSegmentID = pomodoroRuns
            .first { $0.id == phase.runID }?
            .sessionID
            .flatMap { sessionID in activeSegments.first { $0.sessionID == sessionID }?.id }
        let didCancel = try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).cancel(phase: phase)
        }.events.isEmpty == false
        if didCancel, let focusSegmentID {
            recordRecentlyStopped(segmentID: focusSegmentID)
        }
        return didCancel
    }
}
