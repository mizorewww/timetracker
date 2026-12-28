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
        var newlyProcessed: [UUID] = []

        for command in commands {
            guard seen.insert(command.id).inserted else { continue }
            let effectiveNow = min(command.issuedAt, now)
            do {
                try events.formUnion(execute(command, at: effectiveNow))
            } catch {
                Self.logger.error(
                    "Watch command \(command.id.uuidString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
                )
            }
            newlyProcessed.append(command.id)
        }

        WatchProcessedCommandStore.record(newlyProcessed, defaults: processedIDDefaults)
        return events
    }

    private func execute(
        _ command: WatchTimerCommand,
        at effectiveNow: Date
    ) throws -> Set<StoreDomainEvent> {
        switch command.action {
        case let .start(taskID, alongside):
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            if let taskID {
                do {
                    return try timer.start(
                        taskID: taskID,
                        source: .watch,
                        movesToToday: true,
                        alongside: alongside,
                        segmentID: command.id
                    ).events
                } catch SystemActionCommandError.taskNotFound {
                    return try timer.start(
                        taskID: TimeSession.unassignedTaskID,
                        source: .watch,
                        movesToToday: false,
                        alongside: alongside,
                        segmentID: command.id
                    ).events
                }
            }
            return try timer.start(
                taskID: TimeSession.unassignedTaskID,
                source: .watch,
                movesToToday: false,
                alongside: alongside,
                segmentID: command.id
            ).events

        case let .stop(segmentID):
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            return try timer.stop(segmentID: segmentID).events

        case .goBack:
            let timer = StoreScopedTimerCommandCoordinator(session: session, nowProvider: { effectiveNow })
            return try timer.goBack(source: .watch, segmentID: command.id).events

        case let .moveBoundary(segmentID, edge, date):
            let segments = StoreScopedSegmentCommandCoordinator(session: session, nowProvider: { effectiveNow })
            return try segments.moveBoundary(segmentID: segmentID, edge: edge, to: date).events

        case let .setNote(segmentID, text):
            let segments = StoreScopedSegmentCommandCoordinator(session: session, nowProvider: { effectiveNow })
            return try segments.setNote(segmentID: segmentID, note: text).events

        case let .addInboxItem(text):
            let inbox = StoreScopedInboxCommandCoordinator(session: session)
            let didAdd = try inbox.add(title: text, id: command.id, capturedAt: effectiveNow)
            return didAdd ? [.inboxChanged] : []
        }
    }
}
