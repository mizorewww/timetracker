import AppIntents
import Foundation
import SwiftData
import UIKit

struct AddInboxItemIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Inbox Item"
    static var description = IntentDescription("Capture a loose item in Time Tracker Inbox.")
    static var openAppWhenRun = false

    @Parameter(title: "Title")
    var titleText: String

    @MainActor
    func perform() async throws -> some IntentResult {
        let didAdd = try StoreScopedInboxCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).add(title: titleText)
        SystemActionEffects.apply(events: didAdd ? [.inboxChanged] : [])
        return .result()
    }
}

struct StartTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Timer"
    static var description = IntentDescription("Start tracking time for a task, or start an unsorted timer when empty.")
    static var openAppWhenRun = false

    @Parameter(title: "Task")
    var task: TaskNodeAppEntity?

    @Parameter(title: "Run Alongside", default: false)
    var alongside: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        let taskID = try task?.uuid() ?? TimeSession.unassignedTaskID
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).start(
            taskID: taskID,
            source: .shortcut,
            movesToToday: task != nil,
            alongside: alongside
        )
        SystemActionEffects.apply(events: outcome.events)
        return .result()
    }
}

struct GoBackTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Continue Previous Timer"
    static var description = IntentDescription("Resume the most recently stopped timer.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).startPrevious(source: .shortcut)
        SystemActionEffects.apply(events: outcome.events)
        return .result()
    }
}

struct StopTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop Timer"
    static var description = IntentDescription("Stop a specific running Time Tracker timer.")
    static var openAppWhenRun = false

    @Parameter(title: "Timer")
    var timer: ActiveTimerAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let targetID = try timer.uuid()
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).stop(segmentID: targetID)
        SystemActionEffects.apply(events: outcome.events)
        return .result()
    }
}

struct GetActiveTimersIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Running Timers"
    static var description = IntentDescription("List the currently running Time Tracker timers.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ActiveTimerAppEntity]> {
        let entities = try await ActiveTimerEntityQuery().suggestedEntities()
        return .result(value: entities)
    }
}

struct StopAllTimersIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop All Timers"
    static var description = IntentDescription("Stop every running Time Tracker timer.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).stopAll()
        SystemActionEffects.apply(events: outcome.events)
        return .result()
    }
}

/// Interactive widget button intent: starts or switches to a task directly in
/// the app process without foregrounding the app.
struct WidgetStartTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Timer"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Task ID")
    var taskID: String

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let uuid = UUID(uuidString: taskID) else {
            throw SystemActionCommandError.taskNotFound
        }
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).start(taskID: uuid, source: .widget, movesToToday: true)
        SystemActionEffects.apply(events: outcome.events)
        return .result()
    }
}

/// Interactive widget and Live Activity stop button intent.
struct WidgetStopTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop Timer"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let uuid = UUID(uuidString: segmentID) else {
            throw SystemActionCommandError.taskNotFound
        }
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).stop(segmentID: uuid)
        // A tap on one that already stopped does nothing, but its surface is due for a new picture.
        SystemActionEffects.apply(events: outcome.events, forcedSinks: [.widget, .liveActivity])
        return .result()
    }
}

/// Live Activity undo button intent: undoes the latest start or stop change.
struct LiveActivityUndoTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Undo Timer Change"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "Segment ID")
    var segmentID: String

    @Parameter(title: "Change Kind")
    var changeKind: String

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let uuid = UUID(uuidString: segmentID),
              let kind = LiveActivityTimer.UndoKind(rawValue: changeKind)
        else {
            throw SystemActionCommandError.taskNotFound
        }
        let change: TimerChange = switch kind {
        case .start: .start(segmentID: uuid)
        case .stop: .stop(segmentID: uuid)
        }
        // The system takes about a minute longer than asked to take the button away. Until then it works.
        let outcome = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: SystemActionContextProvider.container)
        ).undo(change, source: .widget, within: TimerGoBackPolicy.lateUndoWindow)
        // Force a Live Activity update even on a no-op so an Undo button for an older change clears at once.
        SystemActionEffects.apply(events: outcome.events, forcedSinks: [.liveActivity])
        return .result()
    }
}

/// Opens the focused Inbox quick-capture sheet from the widget or Control Center.
struct OpenInboxCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Capture to Inbox"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await UIApplication.shared.open(SystemSurfaceDeepLinks.newInboxItem)
        return .result()
    }
}

/// What a Mac Catalyst widget button runs: the widget has an intent of the same
/// name, and the system opens the app to run this one.
struct OpenWidgetLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Time Tracker"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @Parameter(title: "Link")
    var link: URL

    @MainActor
    func perform() async throws -> some IntentResult {
        await UIApplication.shared.open(link)
        return .result()
    }
}

#if !targetEnvironment(macCatalyst)
extension StartTimerIntent: LiveActivityIntent {}
extension WidgetStartTimerIntent: LiveActivityIntent {}
extension WidgetStopTimerIntent: LiveActivityIntent {}
extension LiveActivityUndoTimerIntent: LiveActivityIntent {}
#endif

struct ActiveTimerAppEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Running Timer")
    static var defaultQuery = ActiveTimerEntityQuery()

    let id: String
    let title: String
    let path: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: path.isEmpty ? nil : "\(path)"
        )
    }

    func uuid() throws -> UUID {
        guard let uuid = UUID(uuidString: id) else {
            throw SystemActionCommandError.taskNotFound
        }
        return uuid
    }
}

struct ActiveTimerEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [ActiveTimerAppEntity.ID]) async throws -> [ActiveTimerAppEntity] {
        let ids = Set(identifiers)
        return try fetchTimerEntities().filter { ids.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ActiveTimerAppEntity] {
        try fetchTimerEntities()
    }

    @MainActor
    private func fetchTimerEntities() throws -> [ActiveTimerAppEntity] {
        let context = SystemActionContextProvider.makeContext()
        let timeRepository = SwiftDataTimeTrackingRepository(context: context)
        let activeSegments = try timeRepository.activeSegments()
        let catalog = try TrackableTaskCatalog(context: context)
        let sessions = try timeRepository.sessions(ids: Set(activeSegments.map(\.sessionID)))
        let readableSegments = catalog.readableSegments(activeSegments, sessions: sessions)
        let titleSnapshotBySessionID = sessions.reduce(into: [UUID: String]()) { result, session in
            if let title = session.titleSnapshot, title.isEmpty == false {
                result[session.id] = title
            }
        }
        return readableSegments.map { segment in
            let display = TrackedTaskDisplay.resolve(
                taskID: segment.taskID,
                task: catalog.tree.taskByID[segment.taskID],
                parentPath: catalog.tree.taskParentPathByID[segment.taskID],
                titleSnapshot: titleSnapshotBySessionID[segment.sessionID]
            )
            return ActiveTimerAppEntity(
                id: segment.id.uuidString,
                title: display.title,
                path: display.path
            )
        }
    }
}

struct TimeTrackerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddInboxItemIntent(),
            phrases: [
                "Add inbox item in \(.applicationName)",
                "Capture in \(.applicationName)",
            ],
            shortTitle: "Add Inbox Item",
            systemImageName: "tray.and.arrow.down"
        )

        AppShortcut(
            intent: StartTimerIntent(),
            phrases: [
                "Start timer in \(.applicationName)",
                "Track time in \(.applicationName)",
            ],
            shortTitle: "Start Timer",
            systemImageName: "play.fill"
        )

        AppShortcut(
            intent: GoBackTimerIntent(),
            phrases: [
                "Continue previous timer in \(.applicationName)",
                "Resume last timer in \(.applicationName)",
            ],
            shortTitle: "Continue Previous Timer",
            systemImageName: "arrow.uturn.backward"
        )

        AppShortcut(
            intent: StopTimerIntent(),
            phrases: [
                "Stop timer in \(.applicationName)",
                "Stop tracking in \(.applicationName)",
            ],
            shortTitle: "Stop Timer",
            systemImageName: "stop.fill"
        )

        AppShortcut(
            intent: GetActiveTimersIntent(),
            phrases: [
                "Get running timers in \(.applicationName)",
                "What am I tracking in \(.applicationName)",
            ],
            shortTitle: "Get Running Timers",
            systemImageName: "list.bullet"
        )

        AppShortcut(
            intent: StopAllTimersIntent(),
            phrases: [
                "Stop all timers in \(.applicationName)",
                "Stop everything in \(.applicationName)",
            ],
            shortTitle: "Stop All Timers",
            systemImageName: "stop.circle.fill"
        )
    }
}

struct TaskNodeAppEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Task")
    static var defaultQuery = TaskNodeEntityQuery()

    let id: String
    let title: String
    let path: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: path.isEmpty ? nil : "\(path)"
        )
    }

    func uuid() throws -> UUID {
        guard let uuid = UUID(uuidString: id) else {
            throw SystemActionCommandError.taskNotFound
        }
        return uuid
    }
}

struct TaskNodeEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [TaskNodeAppEntity.ID]) async throws -> [TaskNodeAppEntity] {
        let ids = Set(identifiers.compactMap(UUID.init(uuidString:)))
        guard ids.isEmpty == false else { return [] }
        return try fetchTaskEntities().filter { entity in
            guard let id = UUID(uuidString: entity.id) else { return false }
            return ids.contains(id)
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [TaskNodeAppEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty == false else {
            return try await suggestedEntities()
        }
        return try fetchTaskEntities(suggestedOnly: true).filter {
            $0.title.localizedStandardContains(query) ||
                $0.path.localizedStandardContains(query)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [TaskNodeAppEntity] {
        try Array(fetchTaskEntities(suggestedOnly: true).prefix(12))
    }

    @MainActor
    private func fetchTaskEntities(suggestedOnly: Bool = false) throws -> [TaskNodeAppEntity] {
        let catalog = try TrackableTaskCatalog(
            context: SystemActionContextProvider.makeContext()
        )
        let todayKey = TaskRecurrenceDayKey.value(for: Date(), timeZone: .autoupdatingCurrent)
        let tasks = catalog.trackableTasks.filter {
            suggestedOnly == false
                || (catalog.recurrence.workTaskID(for: $0.id) == $0.id
                    && $0.isStartDayInFuture(on: todayKey) == false)
        }
        return tasks.map { task in
            TaskNodeAppEntity(
                id: task.id.uuidString,
                title: task.title,
                path: catalog.tree.taskParentPathByID[task.id] ?? ""
            )
        }
    }
}

@MainActor
enum SystemActionContextProvider {
    static var container: ModelContainer {
        AppModelContainerFactory.shared
    }

    static func makeContext() -> ModelContext {
        ModelContext(container)
    }
}
