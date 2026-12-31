import Foundation

/// The exact phase a scene was showing, so a button on an outdated screen never
/// acts on a later phase of the same run.
nonisolated struct PomodoroPhaseToken: Codable, Hashable, Sendable {
    let runID: UUID
    let stateRaw: String
    let mutationID: UUID

    init(run: PomodoroRun) {
        runID = run.id
        stateRaw = run.stateRaw
        mutationID = run.clientMutationID
    }
}

/// The break that a run is in, to return to it.
nonisolated struct PomodoroBreak {
    let runID: UUID
    let state: PomodoroState
    let startedAt: Date?
    let sessionID: UUID?

    init(run: PomodoroRun) {
        runID = run.id
        state = run.state
        startedAt = run.startedAt
        sessionID = run.sessionID
    }
}
