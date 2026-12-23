import Foundation

/// The exact phase a scene was showing, so a button on an outdated screen never
/// acts on a later phase of the same run.
nonisolated struct PomodoroPhaseToken: Hashable, Sendable {
    let runID: UUID
    let stateRaw: String
    let mutationID: UUID

    @MainActor
    init(run: PomodoroRun) {
        runID = run.id
        stateRaw = run.stateRaw
        mutationID = run.clientMutationID
    }
}
