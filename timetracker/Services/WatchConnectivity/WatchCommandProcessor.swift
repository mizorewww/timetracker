import Foundation
import OSLog
import SwiftData

/// Keeps the recent Watch command IDs already processed by the iPhone so a
/// re-delivered queue never executes a command twice.
nonisolated enum WatchProcessedCommandStore {
    static let limit = 200
    private static let storageKey = "watch.processedCommandIDs"

    static func load(defaults: UserDefaults = AppDefaults.shared) -> [UUID] {
        guard let values = defaults.stringArray(forKey: storageKey) else { return [] }
        return values.compactMap(UUID.init(uuidString:))
    }

    static func record(_ ids: [UUID], defaults: UserDefaults = AppDefaults.shared) {
        guard ids.isEmpty == false else { return }
        var existing = load(defaults: defaults)
        var seen = Set(existing)
        for id in ids where seen.insert(id).inserted {
            existing.append(id)
        }
        if existing.count > limit {
            existing.removeFirst(existing.count - limit)
        }
        defaults.set(existing.map(\.uuidString), forKey: storageKey)
    }

    static func reset(defaults: UserDefaults = AppDefaults.shared) {
        defaults.removeObject(forKey: storageKey)
    }
}

/// Runs Watch command queues directly against the store, so they work whether
/// or not the app has a scene. Open scenes refresh from the committed events
/// and the updated Watch snapshot carries back the processed IDs.
@MainActor
struct WatchCommandProcessor {
    private static let logger = Logger(subsystem: AppIdentity.loggingSubsystem, category: "WatchCommand")

    let session: StoreMutationSession
    var processedIDDefaults: UserDefaults = AppDefaults.shared

    static func handle(_ commands: [WatchTimerCommand]) {
        guard commands.isEmpty == false, AppCloudSync.allowsUserWrites else { return }
        let container = AppModelContainerFactory.shared
        let events = WatchCommandProcessor(session: StoreMutationSession(container: container))
            .process(commands)
        SystemActionEffects.apply(events: events, forcedSinks: [.watch])
    }

    @discardableResult
    func process(
        _ commands: [WatchTimerCommand],
        now: Date = Date()
    ) -> Set<StoreDomainEvent> {
        var seen = Set(WatchProcessedCommandStore.load(defaults: processedIDDefaults))
        var events: Set<StoreDomainEvent> = []
        var segmentAliases: [UUID: UUID] = [:]

        for command in commands {
            guard seen.insert(command.id).inserted else { continue }
            let effectiveNow = min(command.issuedAt, now)
            do {
                try events.formUnion(execute(command, at: effectiveNow, aliases: &segmentAliases))
                WatchProcessedCommandStore.record([command.id], defaults: processedIDDefaults)
            } catch where Self.isBusinessRejection(error) {
                Self.logger.notice(
                    "Watch command \(command.id.uuidString, privacy: .public) rejected: \(error.localizedDescription, privacy: .public)"
                )
                WatchProcessedCommandStore.record([command.id], defaults: processedIDDefaults)
            } catch {
                // Storage/infrastructure failures stop immediately so this and
                // later commands remain pending for redelivery.
                Self.logger.error(
                    "Watch command \(command.id.uuidString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
                )
                break
            }
        }
        return events
    }

    /// Errors thrown when a command is semantically invalid for the current
    /// store state; unlike save/storage errors, retrying them will not help.
    static func isBusinessRejection(_ error: Error) -> Bool {
        error is SystemActionCommandError
            || error is TimeTrackingRepositoryError
            || error is SegmentMutationError
            || error is StoreScopedInboxMutationError
            || error is MissingNameError
            || error is TaskRepositoryError
            || error is TaskRecurrenceMutationError
    }

    private func execute(
        _ command: WatchTimerCommand,
        at effectiveNow: Date,
        aliases: inout [UUID: UUID]
    ) throws -> Set<StoreDomainEvent> {
        switch command.action {
        case let .start(taskID, alongside):
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            let outcome: LedgerCommandResult
            if let taskID {
                do {
                    outcome = try timer.start(
                        taskID: taskID,
                        source: .watch,
                        movesToToday: true,
                        alongside: alongside,
                        segmentID: command.id
                    )
                } catch SystemActionCommandError.taskNotFound {
                    outcome = try timer.start(
                        taskID: TimeSession.unassignedTaskID,
                        source: .watch,
                        movesToToday: false,
                        alongside: alongside,
                        segmentID: command.id
                    )
                }
            } else {
                outcome = try timer.start(
                    taskID: TimeSession.unassignedTaskID,
                    source: .watch,
                    movesToToday: false,
                    alongside: alongside,
                    segmentID: command.id
                )
            }
            if let resolvedID = outcome.segmentID, resolvedID != command.id {
                aliases[command.id] = resolvedID
            }
            return outcome.events

        case let .stop(segmentID, taskID):
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            let resolvedTarget = aliases[segmentID] ?? segmentID
            let outcome = try timer.stop(segmentID: resolvedTarget, fallbackTaskID: taskID)
            if let resolvedID = outcome.segmentID, resolvedID != segmentID {
                aliases[segmentID] = resolvedID
            }
            return outcome.events

        case let .undoStart(segmentID):
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            return try timer.undoStart(
                segmentID: segmentID,
                source: .watch,
                replacementID: command.id
            ).events

        case let .moveBoundary(segmentID, taskID, edge, date):
            let segments = StoreScopedSegmentCommandCoordinator(session: session, nowProvider: { effectiveNow })
            let resolvedTarget = aliases[segmentID] ?? segmentID
            let outcome = try segments.moveBoundary(
                segmentID: resolvedTarget,
                fallbackTaskID: taskID,
                edge: edge,
                to: date
            )
            if let resolvedID = outcome.segmentID, resolvedID != segmentID {
                aliases[segmentID] = resolvedID
            }
            return outcome.events

        case let .setNote(segmentID, taskID, text):
            let segments = StoreScopedSegmentCommandCoordinator(session: session, nowProvider: { effectiveNow })
            let resolvedTarget = aliases[segmentID] ?? segmentID
            let outcome = try segments.setNote(
                segmentID: resolvedTarget,
                fallbackTaskID: taskID,
                note: text
            )
            if let resolvedID = outcome.segmentID, resolvedID != segmentID {
                aliases[segmentID] = resolvedID
            }
            return outcome.events

        case let .addInboxItem(text):
            let inbox = StoreScopedInboxCommandCoordinator(session: session)
            let didAdd = try inbox.add(title: text, id: command.id, capturedAt: effectiveNow)
            return didAdd ? [.inboxChanged] : []
        }
    }
}
