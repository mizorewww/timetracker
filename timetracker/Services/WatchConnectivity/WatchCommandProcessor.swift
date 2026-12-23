import Foundation
import OSLog
import SwiftData

/// Runs timer commands from the Watch directly against the store, so they work
/// whether or not the app has a scene. Open scenes refresh from the committed
/// events like they do after a Shortcuts action.
@MainActor
struct WatchCommandProcessor {
    private static let logger = Logger(subsystem: AppIdentity.loggingSubsystem, category: "WatchCommand")

    let session: StoreMutationSession

    /// The reply always follows with the current state, because a command that
    /// failed usually means the Watch showed an outdated one.
    static func handle(_ command: WatchTimerCommand) -> WatchCommandResult {
        let container = AppModelContainerFactory.shared
        // The emergency store is empty and must not replace what the Watch shows.
        let sinks: Set<CommittedMutationSystemProjectionSink> = AppCloudSync.allowsUserWrites ? [.watch] : []
        do {
            let outcome = try WatchCommandProcessor(session: StoreMutationSession(container: container)).process(command)
            SystemActionEffects.apply(container: container, events: outcome.events, forcedSinks: sinks)
            return outcome.result
        } catch {
            logger.error("Watch command failed: \(error.localizedDescription, privacy: .public)")
            SystemActionEffects.apply(container: container, events: [], forcedSinks: sinks)
            return WatchCommandResult(commandID: command.id, status: .failed)
        }
    }

    func process(
        _ command: WatchTimerCommand,
        now: Date = Date()
    ) throws -> (result: WatchCommandResult, events: Set<StoreDomainEvent>) {
        guard command.isRecent(at: now) else {
            return (WatchCommandResult(commandID: command.id, status: .invalid), [])
        }
        let coordinator = StoreScopedTimerCommandCoordinator(session: session)
        switch (command.type, command.taskID, command.segmentID) {
        case let (.startTask, taskID?, _):
            do {
                let outcome = try coordinator.start(taskID: taskID, source: .watch)
                return (
                    WatchCommandResult(commandID: command.id, status: .success, relatedID: outcome.segmentID),
                    outcome.events
                )
            } catch SystemActionCommandError.taskNotFound {
                return (WatchCommandResult(commandID: command.id, status: .missingTask, relatedID: taskID), [])
            }
        case let (.stopSegment, _, segmentID?):
            let outcome = try coordinator.stop(segmentID: segmentID)
            guard outcome.segmentID == segmentID else {
                return (WatchCommandResult(commandID: command.id, status: .missingSegment, relatedID: segmentID), [])
            }
            return (
                WatchCommandResult(commandID: command.id, status: .success, relatedID: segmentID),
                outcome.events
            )
        default:
            return (WatchCommandResult(commandID: command.id, status: .invalid), [])
        }
    }
}
