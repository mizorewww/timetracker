import Foundation
import SwiftData

extension TimeTrackerStore {
    func startPomodoroForSelectedTask(
        focusSeconds: Int = 25 * 60,
        breakSeconds: Int = 5 * 60,
        longBreakSeconds: Int? = nil,
        targetRounds: Int = 1
    ) throws {
        guard let selectedTaskID else {
            throw StoreError.pomodoroTaskSelectionRequired
        }
        try startPomodoro(
            taskID: selectedTaskID,
            focusSeconds: focusSeconds,
            breakSeconds: breakSeconds,
            longBreakSeconds: longBreakSeconds,
            targetRounds: targetRounds
        )
    }

    func startPomodoro(
        taskID: UUID,
        focusSeconds: Int = 25 * 60,
        breakSeconds: Int = 5 * 60,
        longBreakSeconds: Int? = nil,
        targetRounds: Int = 1
    ) throws {
        try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).start(
                taskID: taskID,
                focusSeconds: focusSeconds,
                breakSeconds: breakSeconds,
                longBreakSeconds: longBreakSeconds,
                targetRounds: targetRounds
            )
        }
    }

    /// Returns false when the run had already left that break.
    @discardableResult
    func resumeActivePomodoroAfterBreak(phase: PomodoroPhaseToken) throws -> Bool {
        try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).resume(phase: phase)
        }.segmentID != nil
    }

    /// Returns false when the run had already left that phase.
    @discardableResult
    func cancelActivePomodoro(phase: PomodoroPhaseToken) throws -> Bool {
        try performLedgerCommand {
            try StoreScopedPomodoroCommandCoordinator(session: $0).cancel(phase: phase)
        }.events.isEmpty == false
    }
}
