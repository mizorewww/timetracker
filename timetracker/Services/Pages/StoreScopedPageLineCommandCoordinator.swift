import Foundation
import SwiftData

/// Identifies which page a set of `PageLine` rows belongs to.
nonisolated enum PageTarget: Hashable, Sendable {
    case day(String)
    case project(UUID)
}

/// Serializes durable `PageLine` writes under the store mutation lock.
@MainActor
struct StoreScopedPageLineCommandCoordinator {
    let session: StoreMutationSession

    func save(
        page: PageTarget,
        from old: [PageEditorLine],
        to new: [PageEditorLine],
        editing: UUID?,
        discarding: Set<UUID> = []
    ) throws -> (events: Set<StoreDomainEvent>, createdTaskIDs: Set<UUID>) {
        var new = new
        for index in new.indices { new[index].text = UserText.typed(new[index].text) }
        return switch page {
        case let .day(key):
            try saveDay(dayKey: key, from: old, to: new, editing: editing, discarding: discarding)
        case let .project(projectID):
            try saveProject(projectID: projectID, from: old, to: new, discarding: discarding)
        }
    }

    private func saveDay(
        dayKey: String,
        from old: [PageEditorLine],
        to new: [PageEditorLine],
        editing: UUID?,
        discarding: Set<UUID>
    ) throws -> (events: Set<StoreDomainEvent>, createdTaskIDs: Set<UUID>) {
        let page = PageTarget.day(dayKey)
        return try session.withFreshMutationContext { context in
            let now = Date(), deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = []
            var createdTaskIDs: Set<UUID> = []

            let existingByID = try fetchLines(for: page, context: context).latestByID()
            let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            let newIDs = Set(new.map(\.id))

            for id in oldByID.keys where !newIDs.contains(id) {
                if let row = existingByID[id], row.deletedAt == nil {
                    row.markDeleted(at: now, deviceID: deviceID)
                    events.insert(.pageLinesChanged)
                }
            }

            for line in new {
                let existing = existingByID[line.id]
                let needsTask = line.kind == .task && line.taskID == nil && line.id != editing && !line.isBlank
                let needsStepClear = line.kind == .task && line.isStep && line.id != editing && line.isBlank
                // An untouched line stays as another device left it, deleted ones too.
                if let existing, let prev = oldByID[line.id], prev.persistedFieldsEqual(line),
                   existing.deletedAt != nil || (!needsTask && !needsStepClear)
                { continue }

                let row = existing ?? insertLine(line, page: page, deviceID: deviceID, in: context)
                // Only what was edited here is written, unless the line is new or back.
                let base = row.deletedAt == nil ? oldByID[line.id] : nil
                let isRewritten = base?.kind != line.kind || base?.text != line.text || base?.isStep != line.isStep || base?.taskID != line.taskID
                var changed = existing == nil
                if row.deletedAt != nil { row.deletedAt = nil; changed = true }
                if base?.kind != line.kind, row.kind != line.kind { row.kind = line.kind; changed = true }
                if base?.sortOrder != line.sortOrder, row.sortOrder != line.sortOrder { row.sortOrder = line.sortOrder; changed = true }

                if !isRewritten, !needsTask, !needsStepClear {
                    // Only moved.
                } else if line.kind != .task {
                    // Keep minutes / reason / completedAt so undo restores them.
                    if row.taskID != nil || row.text != line.text { row.text = line.text; row.dropWhatNoLongerApplies(); changed = true }
                } else if let liveTask = try line.taskID.flatMap({ try taskRepo.task(id: $0) }) {
                    if row.taskID != liveTask.id { row.taskID = liveTask.id; changed = true }
                    let rename = try Self.applyTaskLineTitle(
                        line.text,
                        isStep: line.isStep,
                        clearsEmptyStep: line.id != editing,
                        to: row,
                        taskID: liveTask.id,
                        taskRepo: taskRepo,
                        now: now
                    )
                    if rename.lineChanged { changed = true }
                    if rename.taskChanged { events.insert(.tasksChanged) }
                } else {
                    let cleaned = UserText.singleLine(line.text)
                    if !cleaned.isEmpty, line.id != editing {
                        let created = try taskRepo.createTask(title: cleaned, parentID: nil)
                        row.taskID = created.id; row.text = ""; changed = true
                        createdTaskIDs.insert(created.id)
                        events.insert(.tasksChanged)
                    } else if row.taskID != nil || row.text != cleaned {
                        row.taskID = nil; row.text = cleaned; changed = true
                    }
                }

                if changed {
                    row.markMutated(at: now, deviceID: deviceID)
                    events.insert(.pageLinesChanged)
                }
            }

            // Undo takes back a task it created, unless something was added to it since.
            for taskID in discarding {
                guard let node = try taskRepo.task(id: taskID), try !Self.hasProtectedContent(node, context: context) else { continue }
                node.markDeleted(at: now, deviceID: deviceID)
                events.insert(.tasksChanged)
            }
            return (events, createdTaskIDs)
        }
    }

    /// Makes the tasks of the days whose names were still being typed on this device when the app ended.
    func createTypedTasks() throws -> Bool {
        try session.withFreshMutationContext { context in
            let kind = PageLineKind.task.rawValue, deviceID = DeviceIdentity.current
            let lines = try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate {
                $0.kindRaw == kind && $0.taskID == nil && $0.projectID == nil && $0.deviceID == deviceID && $0.deletedAt == nil
            })).visibleDeduplicatedByID().filter { UserText.singleLine($0.text).isEmpty == false }
            let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            for line in lines {
                line.taskID = try tasks.createTask(title: UserText.singleLine(line.text), parentID: nil).id
                line.text = ""
                line.markMutated(at: Date(), deviceID: deviceID)
            }
            return lines.isEmpty == false
        }
    }

    func setCompleted(lineID: UUID, isCompleted: Bool) throws -> CompletionChange {
        try session.withFreshMutationContext { context in
            var change = CompletionChange()
            guard let line = try Self.visibleLine(id: lineID, context: context), line.kind == .task else { return change }
            let tasks = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            try Self.setCompleted(line, isCompleted: isCompleted, recurrence: tasks.recurrenceFacts(), now: Date(), tasks: tasks, recordingIn: &change)
            change.generatedDays = TaskRecurrenceService(context: context, deviceID: tasks.deviceID, now: Date()).generatedDays
            return change
        }
    }

    /// The task of the line on its day, for the page of that day.
    func generateDay(lineID: UUID) throws {
        try session.withFreshMutationContext { context in
            guard let line = try Self.visibleLine(id: lineID, context: context), let taskID = line.taskID else { return }
            let tasks = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            _ = try TaskRecurrenceService(context: context, deviceID: tasks.deviceID, now: Date())
                .generatingDay(of: taskID, on: line.dayKey, in: tasks.recurrenceFacts())
        }
    }

    /// Ticks the line. The task is done with the last line planned for it on the same day,
    /// today or later, unless the line `keepsOwnCompletion`. One left open in the past keeps
    /// it from nothing. Taking a tick off reopens the task too, or the line would stay done.
    /// Without a `date` it keeps the time from before, or takes `now`.
    static func setCompleted(
        _ line: PageLine, isCompleted: Bool, at date: Date? = nil, recurrence: TaskRecurrenceFacts, now: Date,
        tasks: SwiftDataTaskRepository, recordingIn change: inout CompletionChange
    ) throws {
        var recurrence = recurrence
        if isCompleted, !line.hasCustomStep, let taskID = line.taskID {
            recurrence = try TaskRecurrenceService(context: tasks.context, deviceID: tasks.deviceID, now: now)
                .generatingDay(of: taskID, on: line.dayKey, in: recurrence)
        }
        let next = { (completedAt: Date?) in isCompleted ? date ?? completedAt ?? now : nil }
        let taskID = line.workTaskID(in: recurrence)
        let keepsOwn = line.keepsOwnCompletion(in: recurrence)
        let others = try keepsOwn || !isCompleted ? [] : otherLines(for: taskID, besides: line, recurrence: recurrence, context: tasks.context)
        let today = TaskRecurrenceDayKey.value(for: now, timeZone: .current)
        let isLast = !others.contains { $0.completedAt == nil && ($0.dayKey == line.dayKey || $0.dayKey >= today) }
        // Where the others have ticks of their own this one needs one too, or taking off theirs takes it along.
        if keepsOwn || !isCompleted || !isLast || others.contains(where: { $0.completedAt != nil && !$0.hasCustomStep }) {
            line.setCompletedAt(next(line.completedAt), now: now, deviceID: tasks.deviceID, recordingIn: &change)
        }
        if let taskID, !isCompleted || !keepsOwn && isLast {
            try tasks.setCompletedAt(taskID: taskID, recurrence: recurrence, now: now, recordingIn: &change, next)
        }
    }

    /// The other lines, on any day, whose tick acts on the same task.
    private static func otherLines(for taskID: UUID?, besides line: PageLine, recurrence: TaskRecurrenceFacts, context: ModelContext) throws -> [PageLine] {
        let ids = [taskID, line.taskID, taskID.map(recurrence.repeatingTaskID)]
        return try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { ids.contains($0.taskID) }))
            .visibleDeduplicatedByID()
            .filter { $0.id != line.id && $0.kind == .task && $0.workTaskID(in: recurrence) == taskID }
    }

    private func fetchLines(for page: PageTarget, context: ModelContext) throws -> [PageLine] {
        switch page {
        case let .day(key): try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.dayKey == key }))
        case let .project(id): try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.projectID == id }))
        }
    }

    private func insertLine(_ line: PageEditorLine, page: PageTarget, deviceID: String, in context: ModelContext) -> PageLine {
        let dayKey = if case let .day(key) = page { key } else { "" }
        let row = PageLine(id: line.id, dayKey: dayKey, kind: line.kind, sortOrder: line.sortOrder, deviceID: deviceID)
        if case let .project(projectID) = page { row.projectID = projectID }
        context.insert(row)
        return row
    }

    static func visibleLine(id: UUID, context: ModelContext) throws -> PageLine? {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID().first
    }

    /// Renames a custom step's text on `row`, or the linked task's title otherwise.
    static func applyTaskLineTitle(
        _ text: String,
        isStep: Bool,
        clearsEmptyStep: Bool,
        to row: PageLine,
        taskID: UUID,
        taskRepo: SwiftDataTaskRepository,
        now: Date
    ) throws -> (lineChanged: Bool, taskChanged: Bool) {
        let cleaned = UserText.singleLine(text)
        if isStep {
            if cleaned.isEmpty {
                guard clearsEmptyStep, !row.text.isEmpty || row.completedAt != nil else { return (false, false) }
                row.text = ""; row.dropWhatNoLongerApplies()
                return (true, false)
            }
            guard row.text != cleaned else { return (false, false) }
            row.text = cleaned
            return (true, false)
        }
        var lineChanged = false
        if !row.text.isEmpty { row.text = ""; row.dropWhatNoLongerApplies(); lineChanged = true }
        let taskChanged = try !cleaned.isEmpty && (taskRepo.updateTaskTitle(taskID: taskID, title: cleaned, now: now))
        return (lineChanged, taskChanged)
    }
}
