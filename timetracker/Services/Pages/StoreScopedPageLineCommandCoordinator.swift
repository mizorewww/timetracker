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
        switch page {
        case let .day(key):
            try saveDay(dayKey: key, from: old, to: new, editing: editing, discarding: discarding)
        case let .project(projectID):
            try saveProject(projectID: projectID, from: old, to: new, editing: editing, discarding: discarding)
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
                var changed = existing == nil
                if row.deletedAt != nil { row.deletedAt = nil; changed = true }
                if row.kind != line.kind { row.kind = line.kind; changed = true }
                if row.sortOrder != line.sortOrder { row.sortOrder = line.sortOrder; changed = true }

                if line.kind != .task {
                    // Keep minutes / reason / completedAt so undo restores them.
                    if row.taskID != nil || row.text != line.text { row.taskID = nil; row.text = line.text; changed = true }
                } else if let liveTask = try line.taskID.flatMap({ try taskRepo.task(id: $0) }) {
                    if row.taskID != liveTask.id { row.taskID = liveTask.id; changed = true }
                    let cleaned = UserText.singleLine(line.text)
                    if line.isStep {
                        if cleaned.isEmpty {
                            if line.id != editing, !row.text.isEmpty || row.completedAt != nil {
                                row.text = ""; row.completedAt = nil; changed = true
                            }
                        } else if row.text != cleaned { row.text = cleaned; changed = true }
                    } else {
                        if !row.text.isEmpty { row.text = ""; row.completedAt = nil; changed = true }
                        if !cleaned.isEmpty, try taskRepo.updateTaskTitle(taskID: liveTask.id, title: cleaned) {
                            events.insert(.tasksChanged)
                        }
                    }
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

            // Delete newly created tasks on Undo only when they have no time, notes, subtasks, or checklist items.
            for taskID in discarding {
                guard let node = try taskRepo.task(id: taskID) else { continue }
                let hasNotes = UserText.note(node.notes) != nil
                let hasTime = try !context.fetch(
                    FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.taskID == taskID })
                ).visibleDeduplicatedByID().isEmpty
                let hasSubtasks = try !context.fetch(
                    FetchDescriptor<TaskNode>(predicate: #Predicate { $0.parentID == taskID })
                ).visibleDeduplicatedByID().isEmpty
                let hasChecklist = try !context.fetch(
                    FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
                ).visibleDeduplicatedByID().isEmpty
                if !hasNotes, !hasTime, !hasSubtasks, !hasChecklist {
                    node.markDeleted(at: now, deviceID: deviceID)
                    events.insert(.tasksChanged)
                }
            }
            return (events, createdTaskIDs)
        }
    }

    func setCompleted(lineID: UUID, isCompleted: Bool) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context), line.kind == .task else { return [] }
            let now = Date(), deviceID = DeviceIdentity.current
            let repo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            if let taskID = line.taskID, !line.hasCustomStep {
                return try repo.setTaskCompleted(taskID: taskID, isCompleted: isCompleted) ? [.tasksChanged] : []
            }
            var events: Set<StoreDomainEvent> = []
            if (line.completedAt != nil) != isCompleted {
                line.completedAt = isCompleted ? now : nil
                line.markMutated(at: now, deviceID: deviceID)
                events.insert(.pageLinesChanged)
            }
            if !isCompleted, let taskID = line.taskID,
               try repo.setTaskCompleted(taskID: taskID, isCompleted: false)
            {
                events.insert(.tasksChanged)
            }
            return events
        }
    }

    func setMinutes(lineID: UUID, minutes: Int?) throws -> Bool {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context) else { return false }
            let normalized = minutes.flatMap { $0 > 0 ? min($0, TaskEstimatePolicy.minuteRange.upperBound) : nil }
            guard line.minutes != normalized else { return false }
            line.minutes = normalized
            line.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return true
        }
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

    private func visibleLine(id: UUID, context: ModelContext) throws -> PageLine? {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID().first
    }
}
