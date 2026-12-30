import Foundation
import OSLog
import SwiftData

/// Keeps the recent Watch command IDs already processed by the iPhone so a
/// re-delivered queue never executes a command twice, and the records they
/// ended up in.
nonisolated enum WatchProcessedCommandStore {
    static let limit = 200
    private static let storageKey = "watch.processedCommandIDs"
    private static let aliasStorageKey = "watch.segmentAliases"

    static func load(defaults: UserDefaults = AppDefaults.shared) -> [UUID] {
        (defaults.stringArray(forKey: storageKey) ?? []).compactMap(UUID.init(uuidString:))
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

    /// The record that holds what the Watch knows as `id`. A start can join an
    /// earlier record, and a later delivery still has to find it.
    static func segmentID(for id: UUID, defaults: UserDefaults = AppDefaults.shared) -> UUID {
        aliases(defaults: defaults).last { $0.id == id }?.segmentID ?? id
    }

    static func recordAlias(_ id: UUID, segmentID: UUID?, defaults: UserDefaults = AppDefaults.shared) {
        guard let segmentID, segmentID != self.segmentID(for: id, defaults: defaults) else { return }
        let entries = aliases(defaults: defaults).filter { $0.id != id } + [Alias(id: id, segmentID: segmentID)]
        defaults.set(try? JSONEncoder().encode(Array(entries.suffix(limit))), forKey: aliasStorageKey)
    }

    static func reset(defaults: UserDefaults = AppDefaults.shared) {
        defaults.removeObject(forKey: storageKey)
        defaults.removeObject(forKey: aliasStorageKey)
    }

    private struct Alias: Codable {
        let id: UUID
        let segmentID: UUID
    }

    private static func aliases(defaults: UserDefaults) -> [Alias] {
        defaults.data(forKey: aliasStorageKey).flatMap { try? JSONDecoder().decode([Alias].self, from: $0) } ?? []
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

        for command in commands {
            guard seen.insert(command.id).inserted else { continue }
            let effectiveNow = min(command.issuedAt, now)
            do {
                try events.formUnion(execute(command, at: effectiveNow))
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

    private func execute(_ command: WatchTimerCommand, at effectiveNow: Date) throws -> Set<StoreDomainEvent> {
        let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
        let segments = StoreScopedSegmentCommandCoordinator(session: session, nowProvider: { effectiveNow })

        // Runs `action` on the record behind `id` and remembers which it was.
        func onRecord(_ id: UUID, _ action: (UUID) throws -> LedgerCommandResult) throws -> Set<StoreDomainEvent> {
            let outcome = try action(WatchProcessedCommandStore.segmentID(for: id, defaults: processedIDDefaults))
            WatchProcessedCommandStore.recordAlias(id, segmentID: outcome.segmentID, defaults: processedIDDefaults)
            return outcome.events
        }

        switch command.action {
        case let .start(taskID, alongside):
            return try onRecord(command.id) {
                try startTimer(taskID: taskID, alongside: alongside, segmentID: $0, using: timer)
            }
        case let .stop(segmentID, taskID):
            return try onRecord(segmentID) { try timer.stop(segmentID: $0, fallbackTaskID: taskID) }
        case let .undoStart(segmentID):
            let started = WatchProcessedCommandStore.segmentID(for: segmentID, defaults: processedIDDefaults)
            return try timer.undo(.start(segmentID: started), source: .watch, replacementID: command.id).events
        case let .moveBoundary(segmentID, taskID, edge, date):
            return try onRecord(segmentID) {
                try segments.moveBoundary(segmentID: $0, fallbackTaskID: taskID, edge: edge, to: date)
            }
        case let .setNote(segmentID, taskID, text):
            return try onRecord(segmentID) {
                try segments.setNote(segmentID: $0, fallbackTaskID: taskID, note: text)
            }
        case let .addInboxItem(text):
            let didAdd = try StoreScopedInboxCommandCoordinator(session: session)
                .add(title: text, id: command.id, capturedAt: effectiveNow)
            return didAdd ? [.inboxChanged] : []
        }
    }

    private func startTimer(
        taskID: UUID?,
        alongside: Bool,
        segmentID: UUID,
        using timer: StoreScopedTimerCommandCoordinator
    ) throws -> LedgerCommandResult {
        if let taskID {
            do {
                return try timer.start(
                    taskID: taskID, source: .watch, movesToToday: true,
                    alongside: alongside, segmentID: segmentID
                )
            } catch TimeTrackingRepositoryError.taskUnavailable {}
        }
        return try timer.start(
            taskID: TimeSession.unassignedTaskID, source: .watch, movesToToday: false,
            alongside: alongside, segmentID: segmentID
        )
    }
}
