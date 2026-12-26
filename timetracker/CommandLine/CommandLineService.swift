import CryptoKit
import Foundation
import SwiftData

/// Answers the command line in the app, through the same commands as every
/// other surface.
@MainActor
struct CommandLineService {
    let session: StoreMutationSession

    func reply(to data: Data) async -> Data {
        let reply: CommandLineReply
        do {
            let request = try CommandLineCoding.decode(CommandLineRequest.self, from: data)
            if let commit = request.commit {
                try await save(commit)
                reply = CommandLineReply()
            } else {
                reply = try await CommandLineReply(state: state())
            }
        } catch {
            reply = CommandLineReply(error: CommandLineError(refusal: error))
        }
        return (try? CommandLineCoding.encode(reply)) ?? Data()
    }

    // MARK: - Reading

    func state() async throws -> CommandLineState {
        let snapshot = try await workspace.captureSnapshot()
        let checklists = Dictionary(grouping: snapshot.checklistItems, by: \.taskID)
        let context = ModelContext(session.container)
        let time = SwiftDataTimeTrackingRepository(context: context)
        let segments = try time.activeSegments()
        let timers = try TrackableTaskCatalog(context: context).readableSegments(
            segments, sessions: time.sessions(ids: Set(segments.map(\.sessionID)))
        )
        let inbox = try context.fetch(FetchDescriptor<InboxItem>())
            .visibleDeduplicatedByID()
            .filter { $0.isCompleted == false }
            .sorted { $0.sortOrder < $1.sortOrder }
        return try CommandLineState(
            revision: Self.revision(of: snapshot),
            categories: snapshot.categories.map { .init(id: $0.id, title: $0.title) },
            tasks: snapshot.tasks.map { task in
                .init(
                    id: task.id,
                    title: task.title,
                    parentID: task.parentID,
                    categoryID: task.categoryID,
                    notes: task.notes,
                    estimatedMinutes: task.estimatedMinutes,
                    dueAt: task.dueAt,
                    archived: task.isArchived,
                    goal: task.quantityGoal,
                    daily: task.dailyRecurrence?.isEnabled == true,
                    isDailyOccurrence: task.isDailyOccurrence,
                    checklist: (checklists[task.id] ?? []).map { .init(id: $0.id, title: $0.title, done: $0.isCompleted) }
                )
            },
            timers: timers.map { .init(id: $0.id, taskID: $0.taskID, startedAt: $0.startedAt) },
            inbox: inbox.map { .init(id: $0.id, title: $0.title) }
        )
    }

    private var workspace: StoreScopedAITaskWorkspaceCoordinator {
        StoreScopedAITaskWorkspaceCoordinator(session: session)
    }

    private static func revision(of snapshot: AITaskWorkspaceSnapshot) throws -> String {
        try SHA256.hash(data: CommandLineCoding.encode(snapshot)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Writing

    /// Timers stop first, because a task with a running timer cannot be
    /// archived, and start last, because their task may be new. The changes to
    /// tasks are saved together; the timers and the Inbox are saved on their own.
    private func save(_ commit: CommandLineCommit) async throws {
        let workspace = workspace
        let baseline = try await workspace.captureSnapshot()
        guard try Self.revision(of: baseline) == commit.revision else { throw AITaskWorkspaceError.workspaceChanged }
        var overlay = AITaskWorkspaceOverlay(snapshot: baseline)
        for change in commit.changes {
            try overlay.apply(change)
        }
        guard commit.isDryRun != true else { return }

        var events: Set<StoreDomainEvent> = []
        var saved: [String] = []
        defer { SystemActionEffects.apply(events: events) }
        do {
            let timers = StoreScopedTimerCommandCoordinator(session: session)
            for segmentID in commit.stops {
                try events.formUnion(timers.stop(segmentID: segmentID).events)
                saved = ["timers stopped"]
            }
            if overlay.operations.isEmpty == false {
                try await events.formUnion(workspace.apply(overlay.operations, to: baseline))
                saved.append("tasks saved")
            }
            for taskID in commit.starts {
                try events.formUnion(timers.start(taskID: taskID, source: .shortcut, movesToToday: true).events)
                saved.append("timer started")
            }
            for title in commit.inbox where try StoreScopedInboxCommandCoordinator(session: session).add(title: title) {
                events.insert(.inboxChanged)
                saved.append("Inbox item added")
            }
        } catch where saved.isEmpty == false {
            throw CommandLineError(
                code: .partial,
                message: "\(CommandLineError(refusal: error).message) Already done: \(saved.joined(separator: ", "))."
            )
        }
    }
}

private nonisolated extension CommandLineError {
    init(refusal error: any Error) {
        self = switch error {
        case let error as CommandLineError: error
        case AITaskWorkspaceError.workspaceChanged:
            CommandLineError(code: .conflict, message: "The tasks changed meanwhile.")
        // The case name and its IDs tell an agent what to correct.
        case let error as AITaskWorkspaceOverlayError:
            CommandLineError(code: .refused, message: String(describing: error))
        case let error as DecodingError:
            CommandLineError(code: .refused, message: String(describing: error))
        default: CommandLineError(code: .refused, message: error.localizedDescription)
        }
    }
}

private nonisolated extension AITaskWorkspaceOverlay {
    /// What the command line does not know, like icons, stays as it is.
    mutating func apply(_ change: CommandLineCommit.Change) throws {
        switch change {
        case let .createCategory(id, values):
            _ = try createCategory(id: id, .init(
                title: values.title,
                iconName: ChecklistVisualSanitizer.defaultIcon,
                colorHex: ChecklistVisualSanitizer.defaultColor,
                includesInForecast: true
            ))
        case let .updateCategory(id, values):
            guard let before = category(id: id) else { throw AITaskWorkspaceOverlayError.categoryUnavailable(id) }
            _ = try updateCategory(id: id, .init(
                title: values.title,
                iconName: before.iconName,
                colorHex: before.colorHex,
                includesInForecast: before.includesInForecast
            ))
        case let .createTask(id, values):
            _ = try createTask(id: id, values.workspaceValues(replacing: nil))
        case let .updateTask(id, values):
            guard let before = task(id: id) else { throw AITaskWorkspaceOverlayError.taskUnavailable(id) }
            if before.hasQuantityProgress, values.goal == nil {
                throw CommandLineError(
                    code: .refused, message: "Removing the goal of \"\(before.path)\" would delete its recorded progress."
                )
            }
            _ = try updateTask(id: id, values.workspaceValues(replacing: before))
        case let .archiveTask(id):
            _ = try archiveTask(id: id)
        case let .restoreTask(id):
            _ = try restoreTask(id: id)
        case let .createChecklistItem(id, taskID, values):
            _ = try createChecklistItem(id: id, taskID: taskID, .init(
                title: values.title,
                isCompleted: values.done,
                iconName: ChecklistVisualSanitizer.defaultIcon,
                colorHex: ChecklistVisualSanitizer.defaultColor
            ))
        case let .updateChecklistItem(id, values):
            guard let before = checklistItem(id: id) else {
                throw AITaskWorkspaceOverlayError.checklistItemUnavailable(id)
            }
            _ = try updateChecklistItem(id: id, .init(
                title: values.title,
                isCompleted: values.done,
                iconName: before.iconName,
                colorHex: before.colorHex
            ))
        }
    }
}

private nonisolated extension CommandLineCommit.TaskValues {
    func workspaceValues(replacing before: AITaskWorkspaceTask?) -> AITaskWorkspaceTask.Values {
        var recurrence = before?.dailyRecurrence
        if recurrence != nil {
            recurrence?.isEnabled = daily
        } else if daily {
            recurrence = TaskDailyRecurrenceDraft()
        }
        return AITaskWorkspaceTask.Values(
            title: title,
            parentID: parentID,
            categoryID: categoryID,
            notes: notes,
            estimatedMinutes: estimatedMinutes,
            dueAt: dueAt,
            iconName: before?.iconName ?? ChecklistVisualSanitizer.defaultIcon,
            colorHex: before?.colorHex ?? ChecklistVisualSanitizer.defaultColor,
            quantityGoal: goal,
            dailyRecurrence: recurrence
        )
    }
}
