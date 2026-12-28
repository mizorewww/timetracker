import Foundation
import SwiftData

nonisolated struct PageLineRecordSnapshot: Equatable, Sendable {
    let id: UUID
    let dayKey: String
    let kind: PageLineKind
    let text: String
    let taskID: UUID?
    let minutes: Int?
    let reason: String?
    let completedAt: Date?
    let sortOrder: Double

    init(
        id: UUID,
        dayKey: String,
        kind: PageLineKind,
        text: String,
        taskID: UUID?,
        minutes: Int?,
        reason: String?,
        completedAt: Date?,
        sortOrder: Double
    ) {
        self.id = id
        self.dayKey = dayKey
        self.kind = kind
        self.text = text
        self.taskID = taskID
        self.minutes = minutes
        self.reason = reason
        self.completedAt = completedAt
        self.sortOrder = sortOrder
    }

    init(_ line: PageLine) {
        id = line.id
        dayKey = line.dayKey
        kind = line.kind
        text = line.text
        taskID = line.taskID
        minutes = line.minutes
        reason = line.reason
        completedAt = line.completedAt
        sortOrder = line.sortOrder
    }
}

/// Serializes all durable `PageLine` edits under the store mutation lock.
/// Views never mutate SwiftData directly.
@MainActor
struct StoreScopedPageLineCommandCoordinator {
    let session: StoreMutationSession

    func saveTextLine(
        id: UUID,
        dayKey: String,
        kind: PageLineKind,
        text: String,
        sortOrder: Double? = nil
    ) throws -> Bool {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            if let existing = try visibleLine(id: id, context: context) {
                let targetSort = sortOrder ?? existing.sortOrder
                guard existing.kind != kind || existing.text != text || existing.sortOrder != targetSort
                    || existing.taskID != nil
                else { return false }
                existing.kind = kind
                existing.text = text
                existing.sortOrder = targetSort
                if kind != .task {
                    existing.taskID = nil
                    existing.minutes = nil
                    existing.reason = nil
                    existing.completedAt = nil
                }
                existing.markMutated(at: now, deviceID: deviceID)
                return true
            }
            let dayLines = try visibleLines(dayKey: dayKey, context: context)
            let order = sortOrder ?? SortOrderPolicy.after(dayLines.map(\.sortOrder).max())
            let line = PageLine(
                id: id,
                dayKey: dayKey,
                kind: kind,
                text: text,
                sortOrder: order,
                deviceID: deviceID
            )
            context.insert(line)
            return true
        }
    }

    func updateLineText(
        lineID: UUID,
        dayKey: String,
        kind: PageLineKind,
        text: String
    ) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)

            if let existing = try visibleLine(id: lineID, context: context) {
                if existing.kind == .task {
                    if let taskID = existing.taskID {
                        if existing.hasCustomStep {
                            let cleaned = UserText.singleLine(text)
                            guard existing.text != cleaned else { return [] }
                            existing.text = cleaned
                            if cleaned.isEmpty { existing.completedAt = nil }
                            existing.markMutated(at: now, deviceID: deviceID)
                            return [.pageLinesChanged]
                        } else {
                            let cleaned = UserText.singleLine(text)
                            guard cleaned.isEmpty == false else { return [] }
                            let changed = try taskRepo.updateTaskTitle(taskID: taskID, title: cleaned)
                            return changed ? [.tasksChanged] : []
                        }
                    } else {
                        let cleaned = UserText.singleLine(text)
                        guard cleaned.isEmpty == false else {
                            if existing.text.isEmpty == false {
                                existing.text = ""
                                existing.markMutated(at: now, deviceID: deviceID)
                                return [.pageLinesChanged]
                            }
                            return []
                        }
                        let task = try taskRepo.createTask(title: cleaned, parentID: nil)
                        existing.taskID = task.id
                        existing.text = ""
                        existing.markMutated(at: now, deviceID: deviceID)
                        return [.tasksChanged, .pageLinesChanged]
                    }
                } else {
                    guard existing.text != text else { return [] }
                    existing.text = text
                    existing.markMutated(at: now, deviceID: deviceID)
                    return [.pageLinesChanged]
                }
            }

            // First save of an unsaved draft line.
            if kind == .task {
                let cleaned = UserText.singleLine(text)
                guard cleaned.isEmpty == false else { return [] }
                let task = try taskRepo.createTask(title: cleaned, parentID: nil)
                let dayLines = try visibleLines(dayKey: dayKey, context: context)
                let line = PageLine(
                    id: lineID,
                    dayKey: dayKey,
                    kind: .task,
                    text: "",
                    taskID: task.id,
                    sortOrder: SortOrderPolicy.after(dayLines.map(\.sortOrder).max()),
                    deviceID: deviceID
                )
                context.insert(line)
                return [.tasksChanged, .pageLinesChanged]
            } else {
                guard text.isEmpty == false else { return [] }
                let dayLines = try visibleLines(dayKey: dayKey, context: context)
                let line = PageLine(
                    id: lineID,
                    dayKey: dayKey,
                    kind: kind,
                    text: text,
                    sortOrder: SortOrderPolicy.after(dayLines.map(\.sortOrder).max()),
                    deviceID: deviceID
                )
                context.insert(line)
                return [.pageLinesChanged]
            }
        }
    }

    func setKind(
        lineID: UUID,
        dayKey: String,
        kind: PageLineKind,
        currentText: String
    ) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)

            if let existing = try visibleLine(id: lineID, context: context) {
                if kind == .task {
                    if existing.kind == .task, existing.taskID != nil { return [] }
                    let cleaned = UserText.singleLine(currentText)
                    if cleaned.isEmpty {
                        guard existing.kind != .task else { return [] }
                        existing.kind = .task
                        existing.text = ""
                        existing.markMutated(at: now, deviceID: deviceID)
                        return [.pageLinesChanged]
                    }
                    let task = try taskRepo.createTask(title: cleaned, parentID: nil)
                    existing.kind = .task
                    existing.taskID = task.id
                    existing.text = ""
                    existing.completedAt = nil
                    existing.markMutated(at: now, deviceID: deviceID)
                    return [.tasksChanged, .pageLinesChanged]
                } else {
                    guard existing.kind != kind || existing.text != currentText || existing.taskID != nil else {
                        return []
                    }
                    existing.kind = kind
                    existing.text = currentText
                    existing.taskID = nil
                    existing.minutes = nil
                    existing.reason = nil
                    existing.completedAt = nil
                    existing.markMutated(at: now, deviceID: deviceID)
                    return [.pageLinesChanged]
                }
            }

            let dayLines = try visibleLines(dayKey: dayKey, context: context)
            let order = SortOrderPolicy.after(dayLines.map(\.sortOrder).max())
            if kind == .task {
                let cleaned = UserText.singleLine(currentText)
                if cleaned.isEmpty {
                    let line = PageLine(
                        id: lineID, dayKey: dayKey, kind: .task, text: "", sortOrder: order, deviceID: deviceID
                    )
                    context.insert(line)
                    return [.pageLinesChanged]
                }
                let task = try taskRepo.createTask(title: cleaned, parentID: nil)
                let line = PageLine(
                    id: lineID,
                    dayKey: dayKey,
                    kind: .task,
                    text: "",
                    taskID: task.id,
                    sortOrder: order,
                    deviceID: deviceID
                )
                context.insert(line)
                return [.tasksChanged, .pageLinesChanged]
            }
            let line = PageLine(
                id: lineID,
                dayKey: dayKey,
                kind: kind,
                text: currentText,
                sortOrder: order,
                deviceID: deviceID
            )
            context.insert(line)
            return [.pageLinesChanged]
        }
    }

    func linkExistingTask(
        dayKey: String,
        taskID: UUID,
        replacingEmptyLineID: UUID?,
        insertAfterLineID: UUID?
    ) throws -> UUID? {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            guard try SwiftDataTaskRepository(context: context, deviceID: deviceID).task(id: taskID) != nil else {
                return nil
            }
            var lines = try visibleLines(dayKey: dayKey, context: context)

            if let replacingEmptyLineID,
               let existing = lines.first(where: { $0.id == replacingEmptyLineID }),
               existing.taskID == nil,
               existing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                existing.kind = .task
                existing.taskID = taskID
                existing.text = ""
                existing.completedAt = nil
                existing.markMutated(at: now, deviceID: deviceID)
                return existing.id
            }

            let newLine = PageLine(
                dayKey: dayKey,
                kind: .task,
                text: "",
                taskID: taskID,
                sortOrder: 0,
                deviceID: deviceID
            )
            context.insert(newLine)

            if let insertAfterLineID, let anchorIndex = lines.firstIndex(where: { $0.id == insertAfterLineID }) {
                lines.insert(newLine, at: anchorIndex + 1)
            } else {
                lines.append(newLine)
            }
            renumber(lines, at: now, deviceID: deviceID)
            return newLine.id
        }
    }

    func setStepText(lineID: UUID, stepText: String?) throws -> Bool {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context) else { return false }
            let cleaned = UserText.singleLine(stepText ?? "")
            guard line.text != cleaned else { return false }
            line.text = cleaned
            if cleaned.isEmpty { line.completedAt = nil }
            line.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return true
        }
    }

    func setEstimatedMinutes(lineID: UUID, minutes: Int?) throws -> Bool {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context) else { return false }
            let normalized: Int? = if let minutes, minutes > 0 {
                min(minutes, TaskEstimatePolicy.minuteRange.upperBound)
            } else {
                nil
            }
            guard line.minutes != normalized else { return false }
            line.minutes = normalized
            line.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return true
        }
    }

    func toggleCompletion(lineID: UUID) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context), line.kind == .task else { return [] }
            let now = Date()
            let deviceID = DeviceIdentity.current
            if let taskID = line.taskID {
                if line.hasCustomStep {
                    line.completedAt = line.completedAt == nil ? now : nil
                    line.markMutated(at: now, deviceID: deviceID)
                    return [.pageLinesChanged]
                }
                let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
                guard let task = try taskRepo.task(id: taskID) else { return [] }
                _ = try taskRepo.setTaskCompleted(taskID: taskID, isCompleted: task.isCompleted == false)
                return [.tasksChanged]
            }
            line.completedAt = line.completedAt == nil ? now : nil
            line.markMutated(at: now, deviceID: deviceID)
            return [.pageLinesChanged]
        }
    }

    func deleteLine(lineID: UUID) throws -> PageLineRecordSnapshot? {
        try session.withFreshMutationContext { context in
            guard let line = try visibleLine(id: lineID, context: context) else { return nil }
            let snapshot = PageLineRecordSnapshot(line)
            line.markDeleted(at: Date(), deviceID: DeviceIdentity.current)
            return snapshot
        }
    }

    func restoreLine(_ snapshot: PageLineRecordSnapshot) throws -> Bool {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let lineID = snapshot.id
            let existing = try context.fetch(
                FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == lineID })
            ).deduplicatedByID().first
            let target: PageLine
            if let existing {
                target = existing
            } else {
                target = PageLine(
                    id: snapshot.id,
                    dayKey: snapshot.dayKey,
                    kind: snapshot.kind,
                    text: snapshot.text,
                    taskID: snapshot.taskID,
                    minutes: snapshot.minutes,
                    reason: snapshot.reason,
                    completedAt: snapshot.completedAt,
                    sortOrder: snapshot.sortOrder,
                    deviceID: deviceID
                )
                context.insert(target)
            }
            target.dayKey = snapshot.dayKey
            target.kind = snapshot.kind
            target.text = snapshot.text
            target.taskID = snapshot.taskID
            target.minutes = snapshot.minutes
            target.reason = snapshot.reason
            target.completedAt = snapshot.completedAt
            target.sortOrder = snapshot.sortOrder
            target.deletedAt = nil
            target.markMutated(at: now, deviceID: deviceID)
            return true
        }
    }

    func splitLine(
        lineID: UUID,
        dayKey: String,
        currentKind: PageLineKind,
        firstText: String,
        insertBefore: Bool = false,
        newLineID: UUID,
        newKind: PageLineKind,
        newText: String
    ) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = [.pageLinesChanged]
            var lines = try visibleLines(dayKey: dayKey, context: context)

            // Ensure current line exists and has updated firstText.
            let currentLine: PageLine
            if let existing = lines.first(where: { $0.id == lineID }) {
                currentLine = existing
                if existing.kind == .task {
                    if let taskID = existing.taskID {
                        if existing.hasCustomStep {
                            let cleaned = UserText.singleLine(firstText)
                            if existing.text != cleaned {
                                existing.text = cleaned
                                if cleaned.isEmpty { existing.completedAt = nil }
                                existing.markMutated(at: now, deviceID: deviceID)
                            }
                        } else {
                            let cleaned = UserText.singleLine(firstText)
                            if cleaned.isEmpty == false,
                               try taskRepo.updateTaskTitle(taskID: taskID, title: cleaned)
                            {
                                events.insert(.tasksChanged)
                            }
                        }
                    } else {
                        let cleaned = UserText.singleLine(firstText)
                        if cleaned.isEmpty == false {
                            let task = try taskRepo.createTask(title: cleaned, parentID: nil)
                            existing.taskID = task.id
                            existing.text = ""
                            existing.markMutated(at: now, deviceID: deviceID)
                            events.insert(.tasksChanged)
                        }
                    }
                } else if existing.text != firstText {
                    existing.text = firstText
                    existing.markMutated(at: now, deviceID: deviceID)
                }
            } else {
                var taskID: UUID?
                var storedText = firstText
                if currentKind == .task {
                    let cleaned = UserText.singleLine(firstText)
                    if cleaned.isEmpty == false {
                        taskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                        storedText = ""
                        events.insert(.tasksChanged)
                    }
                }
                let created = PageLine(
                    id: lineID,
                    dayKey: dayKey,
                    kind: currentKind,
                    text: storedText,
                    taskID: taskID,
                    sortOrder: 0,
                    deviceID: deviceID
                )
                context.insert(created)
                lines.append(created)
                currentLine = created
            }

            // Create the new sibling line.
            var newTaskID: UUID?
            var storedNewText = newText
            if newKind == .task {
                let cleaned = UserText.singleLine(newText)
                if cleaned.isEmpty == false {
                    newTaskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                    storedNewText = ""
                    events.insert(.tasksChanged)
                } else {
                    storedNewText = ""
                }
            }
            let sibling = PageLine(
                id: newLineID,
                dayKey: dayKey,
                kind: newKind,
                text: storedNewText,
                taskID: newTaskID,
                sortOrder: 0,
                deviceID: deviceID
            )
            context.insert(sibling)

            if let index = lines.firstIndex(where: { $0.id == currentLine.id }) {
                lines.insert(sibling, at: insertBefore ? index : index + 1)
            } else {
                lines.append(sibling)
            }
            renumber(lines, at: now, deviceID: deviceID)
            return events
        }
    }

    func insertPastedLines(
        anchorLineID: UUID,
        dayKey: String,
        anchorKind: PageLineKind,
        updatedAnchorText: String,
        additionalLines: [(id: UUID, kind: PageLineKind, text: String)]
    ) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = [.pageLinesChanged]
            var lines = try visibleLines(dayKey: dayKey, context: context)

            let anchor: PageLine
            if let existing = lines.first(where: { $0.id == anchorLineID }) {
                anchor = existing
                if existing.kind == .task {
                    if let taskID = existing.taskID {
                        if existing.hasCustomStep {
                            let cleaned = UserText.singleLine(updatedAnchorText)
                            existing.text = cleaned
                            if cleaned.isEmpty { existing.completedAt = nil }
                            existing.markMutated(at: now, deviceID: deviceID)
                        } else {
                            let cleaned = UserText.singleLine(updatedAnchorText)
                            if cleaned.isEmpty == false,
                               try taskRepo.updateTaskTitle(taskID: taskID, title: cleaned)
                            {
                                events.insert(.tasksChanged)
                            }
                        }
                    } else {
                        let cleaned = UserText.singleLine(updatedAnchorText)
                        if cleaned.isEmpty == false {
                            existing.taskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                            existing.text = ""
                            existing.markMutated(at: now, deviceID: deviceID)
                            events.insert(.tasksChanged)
                        }
                    }
                } else {
                    existing.text = updatedAnchorText
                    existing.markMutated(at: now, deviceID: deviceID)
                }
            } else {
                var taskID: UUID?
                var storedText = updatedAnchorText
                if anchorKind == .task {
                    let cleaned = UserText.singleLine(updatedAnchorText)
                    if cleaned.isEmpty == false {
                        taskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                        storedText = ""
                        events.insert(.tasksChanged)
                    }
                }
                let created = PageLine(
                    id: anchorLineID,
                    dayKey: dayKey,
                    kind: anchorKind,
                    text: storedText,
                    taskID: taskID,
                    sortOrder: 0,
                    deviceID: deviceID
                )
                context.insert(created)
                lines.append(created)
                anchor = created
            }

            var inserted: [PageLine] = []
            for item in additionalLines {
                var taskID: UUID?
                var storedText = item.text
                if item.kind == .task {
                    let cleaned = UserText.singleLine(item.text)
                    if cleaned.isEmpty == false {
                        taskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                        storedText = ""
                        events.insert(.tasksChanged)
                    } else {
                        storedText = ""
                    }
                }
                let row = PageLine(
                    id: item.id,
                    dayKey: dayKey,
                    kind: item.kind,
                    text: storedText,
                    taskID: taskID,
                    sortOrder: 0,
                    deviceID: deviceID
                )
                context.insert(row)
                inserted.append(row)
            }

            if let index = lines.firstIndex(where: { $0.id == anchor.id }) {
                lines.insert(contentsOf: inserted, at: index + 1)
            } else {
                lines.append(contentsOf: inserted)
            }
            renumber(lines, at: now, deviceID: deviceID)
            return events
        }
    }

    func mergeIntoPrevious(
        lineID: UUID,
        previousLineID: UUID,
        mergedText: String
    ) throws -> (deleted: PageLineRecordSnapshot?, events: Set<StoreDomainEvent>) {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = []

            if let prev = try visibleLine(id: previousLineID, context: context) {
                if prev.kind == .task, let taskID = prev.taskID {
                    if prev.hasCustomStep {
                        let cleaned = UserText.singleLine(mergedText)
                        if prev.text != cleaned {
                            prev.text = cleaned
                            prev.markMutated(at: now, deviceID: deviceID)
                            events.insert(.pageLinesChanged)
                        }
                    } else {
                        let cleaned = UserText.singleLine(mergedText)
                        if cleaned.isEmpty == false,
                           try taskRepo.updateTaskTitle(taskID: taskID, title: cleaned)
                        {
                            events.insert(.tasksChanged)
                        }
                    }
                } else if prev.kind == .task, prev.taskID == nil {
                    let cleaned = UserText.singleLine(mergedText)
                    if cleaned.isEmpty == false {
                        prev.taskID = try taskRepo.createTask(title: cleaned, parentID: nil).id
                        prev.text = ""
                        prev.markMutated(at: now, deviceID: deviceID)
                        events.insert(.tasksChanged)
                        events.insert(.pageLinesChanged)
                    }
                } else if prev.text != mergedText {
                    prev.text = mergedText
                    prev.markMutated(at: now, deviceID: deviceID)
                    events.insert(.pageLinesChanged)
                }
            }

            var deletedSnapshot: PageLineRecordSnapshot?
            if let current = try visibleLine(id: lineID, context: context) {
                deletedSnapshot = PageLineRecordSnapshot(current)
                current.markDeleted(at: now, deviceID: deviceID)
                events.insert(.pageLinesChanged)
            }
            return (deletedSnapshot, events)
        }
    }

    func reorderLines(dayKey: String, orderedLineIDs: [UUID]) throws -> Bool {
        try session.withFreshMutationContext { context in
            let lines = try visibleLines(dayKey: dayKey, context: context)
            let byID = lines.latestByID()
            var ordered: [PageLine] = []
            var seen: Set<UUID> = []
            for id in orderedLineIDs {
                if let row = byID[id], seen.insert(id).inserted {
                    ordered.append(row)
                }
            }
            // Keep any rows that were hidden (e.g. unsynced task parent) at the end untouched.
            for row in lines where seen.contains(row.id) == false {
                ordered.append(row)
            }
            return renumber(ordered, at: Date(), deviceID: DeviceIdentity.current)
        }
    }

    func promoteLineBefore(
        lineID: UUID,
        beforeLineID: UUID,
        dayKey: String
    ) throws -> [UUID]? {
        try session.withFreshMutationContext { context in
            var lines = try visibleLines(dayKey: dayKey, context: context)
            let previousOrder = lines.map(\.id)
            guard let sourceIndex = lines.firstIndex(where: { $0.id == lineID }),
                  let targetIndex = lines.firstIndex(where: { $0.id == beforeLineID }),
                  sourceIndex != targetIndex
            else { return nil }
            let moved = lines.remove(at: sourceIndex)
            let adjustedTarget = lines.firstIndex(where: { $0.id == beforeLineID }) ?? 0
            lines.insert(moved, at: adjustedTarget)
            _ = renumber(lines, at: Date(), deviceID: DeviceIdentity.current)
            return previousOrder
        }
    }

    // MARK: - Helpers

    private func visibleLine(id: UUID, context: ModelContext) throws -> PageLine? {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID()
            .first
    }

    private func visibleLines(dayKey: String, context: ModelContext) throws -> [PageLine] {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.dayKey == dayKey }))
            .visibleDeduplicatedByID()
            .sorted { ($0.sortOrder, $0.createdAt, $0.id) < ($1.sortOrder, $1.createdAt, $1.id) }
    }

    @discardableResult
    private func renumber(_ lines: [PageLine], at now: Date, deviceID: String) -> Bool {
        var didMove = false
        for (index, line) in lines.enumerated() {
            let target = SortOrderPolicy.position(index)
            guard line.sortOrder != target else { continue }
            line.sortOrder = target
            line.markMutated(at: now, deviceID: deviceID)
            didMove = true
        }
        return didMove
    }
}
