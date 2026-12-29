import Foundation
import SwiftData

/// Pure date & default-duration helpers for day-timeline scheduling.
nonisolated enum TimelineDateMath {
    static let defaultBlockMinutes = 30
    static let minimumBlockMinutes = 5
    static let snapStepMinutes = 5

    static func dayInterval(for day: Date, calendar: Calendar = .current) -> DateInterval {
        calendar.dateInterval(of: .day, for: day)!
    }

    /// Single source of truth for planned block duration in minutes:
    /// requested -> existing -> task estimate -> 30 min default.
    static func resolvedMinutes(
        requested: Int? = nil,
        existing: Int? = nil,
        taskEstimatedSeconds: Int?
    ) -> Int {
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        if let requested, requested > 0 { return min(requested, cap) }
        if let existing, existing > 0 { return min(existing, cap) }
        if let seconds = taskEstimatedSeconds, seconds > 0 { return min(max(1, seconds / 60), cap) }
        return defaultBlockMinutes
    }

    /// Moves `date` onto `targetDay` preserving local wall-clock hour/minute/second
    /// via Calendar so DST transitions never drift by an hour.
    static func movingTimeOfDay(
        _ date: Date,
        toDay targetDay: Date,
        calendar: Calendar = .current
    ) -> Date {
        let day = calendar.dateComponents([.year, .month, .day], from: targetDay)
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        let combined = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: day.year,
            month: day.month,
            day: day.day,
            hour: time.hour,
            minute: time.minute,
            second: time.second
        )
        return calendar.date(from: combined) ?? calendar.startOfDay(for: targetDay)
    }

    /// Snaps `date` to the nearest `stepMinutes` boundary inside `dayInterval`.
    static func snapped(
        _ date: Date,
        within dayInterval: DateInterval,
        stepMinutes: Int = snapStepMinutes
    ) -> Date {
        let step = TimeInterval(stepMinutes * 60)
        let snapped = (date.timeIntervalSince(dayInterval.start) / step).rounded() * step
        let clamped = min(max(0, snapped), max(0, dayInterval.duration - step))
        return dayInterval.start.addingTimeInterval(clamped)
    }

    /// Snaps `date` up (ceiling) to the next `stepMinutes` boundary.
    static func snappedUp(_ date: Date, stepMinutes: Int = snapStepMinutes) -> Date {
        let step = TimeInterval(stepMinutes * 60)
        return Date(timeIntervalSinceReferenceDate: ceil(date.timeIntervalSinceReferenceDate / step) * step)
    }
}

/// Reversible minimal snapshot for any timeline planning command.
/// Every planning command returns the pre-edit `PlanChange`; `applyPlanChange(_:)`
/// restores it and returns the inverse `PlanChange`.
nonisolated struct PlanChange: Equatable, Sendable {
    struct LineState: Equatable, Sendable {
        let id: UUID
        let dayKey: String
        let startsAt: Date?
        let minutes: Int?
        let sortOrder: Double
        let isDeleted: Bool

        init(_ line: PageLine, isDeleted: Bool? = nil) {
            id = line.id
            dayKey = line.dayKey
            startsAt = line.startsAt
            minutes = line.minutes
            sortOrder = line.sortOrder
            self.isDeleted = isDeleted ?? (line.deletedAt != nil)
        }
    }

    struct SoftDeleteState: Equatable, Sendable {
        let id: UUID
        let isDeleted: Bool
    }

    let line: LineState
    let task: SoftDeleteState?
    let inboxItem: SoftDeleteState?
}

extension StoreScopedPageLineCommandCoordinator {
    /// Single shared rule used by both commands and UI to decide whether
    /// returning a task line to Inbox converts it into an `InboxItem` and
    /// deletes the lonely task.
    static func canReturnLineToInbox(lineID: UUID, in context: ModelContext) throws -> Bool {
        guard let line = try planVisibleLine(id: lineID, context: context),
              line.kind == .task,
              let taskID = line.taskID
        else { return false }
        let taskRepo = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
        guard let task = try taskRepo.task(id: taskID) else { return false }
        return try isLonelyTask(task, excludingLineID: line.id, taskRepo: taskRepo, context: context)
    }

    /// Schedules, moves, resizes, moves across days, or unschedules a task line.
    func planLine(
        lineID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?
    ) throws -> PlanChange? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.planVisibleLine(id: lineID, context: context),
                  line.kind == .task
            else { return nil }

            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let before = PlanChange.LineState(line, isDeleted: false)
            let resolvedMinutes = try resolveStoredMinutes(
                requested: minutes,
                existing: line.minutes,
                startsAt: startsAt,
                taskID: line.taskID,
                taskRepo: taskRepo
            )

            guard line.dayKey != dayKey || line.startsAt != startsAt || line.minutes != resolvedMinutes else {
                return nil
            }

            if line.dayKey != dayKey {
                let targetLines = try planVisibleLines(dayKey: dayKey, context: context)
                line.sortOrder = SortOrderPolicy.after(targetLines.map(\.sortOrder).max())
            }
            line.dayKey = dayKey
            line.startsAt = startsAt
            line.minutes = resolvedMinutes
            line.markMutated(at: Date(), deviceID: deviceID)
            return PlanChange(line: before, task: nil, inboxItem: nil)
        }
    }

    /// Creates a planned task line (creating a new task from `title` or linking
    /// an existing `taskID`) in one atomic transaction.
    func createPlannedLine(
        dayKey: String,
        title: String?,
        taskID: UUID?,
        stepText: String? = nil,
        startsAt: Date?,
        minutes: Int?
    ) throws -> (change: PlanChange, events: Set<StoreDomainEvent>) {
        try session.withFreshMutationContext { context in
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = [.pageLinesChanged]

            let resolvedTaskID: UUID
            let createdTaskState: PlanChange.SoftDeleteState?
            if let existingTaskID = taskID {
                guard try taskRepo.task(id: existingTaskID) != nil else {
                    throw StoreScopedInboxMutationError.taskUnavailable
                }
                resolvedTaskID = existingTaskID
                createdTaskState = nil
            } else {
                let task = try taskRepo.createTask(
                    title: title ?? "",
                    parentID: nil,
                    iconName: TaskVisualPresentation.newTaskSymbolName
                )
                resolvedTaskID = task.id
                createdTaskState = .init(id: task.id, isDeleted: true)
                events.insert(.tasksChanged)
            }

            let line = try insertPlannedLine(
                dayKey: dayKey,
                taskID: resolvedTaskID,
                stepText: stepText ?? "",
                startsAt: startsAt,
                minutes: minutes,
                deviceID: deviceID,
                taskRepo: taskRepo,
                context: context
            )
            return (
                PlanChange(line: PlanChange.LineState(line, isDeleted: true), task: createdTaskState, inboxItem: nil),
                events
            )
        }
    }

    /// Schedules an open inbox item onto the timeline in one transaction,
    /// reusing `StoreScopedInboxCommandCoordinator.createTask`.
    func scheduleInboxItem(
        itemID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?,
        titleOverride: String? = nil
    ) throws -> (change: PlanChange, events: Set<StoreDomainEvent>) {
        try session.withFreshMutationContext { context in
            let inboxCoordinator = StoreScopedInboxCommandCoordinator(session: session)
            guard let item = try inboxCoordinator.visibleItem(id: itemID, context: context),
                  item.isCompleted == false
            else {
                throw StoreScopedInboxMutationError.inboxChanged
            }

            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let task = try StoreScopedInboxCommandCoordinator.createTask(
                from: item,
                titleOverride: titleOverride,
                repository: taskRepo
            )
            item.markDeleted(at: Date(), deviceID: deviceID)

            let line = try insertPlannedLine(
                dayKey: dayKey,
                taskID: task.id,
                stepText: "",
                startsAt: startsAt,
                minutes: minutes,
                deviceID: deviceID,
                taskRepo: taskRepo,
                context: context
            )
            return (
                PlanChange(
                    line: PlanChange.LineState(line, isDeleted: true),
                    task: .init(id: task.id, isDeleted: true),
                    inboxItem: .init(id: item.id, isDeleted: false)
                ),
                [.inboxChanged, .tasksChanged, .pageLinesChanged]
            )
        }
    }

    /// Returns a lonely task line to Inbox (creating an `InboxItem` with step
    /// preserved in notes and deleting the task); non-lonely tasks are left
    /// intact and only this schedule line is removed.
    func returnLineToInbox(
        lineID: UUID
    ) throws -> (change: PlanChange, events: Set<StoreDomainEvent>)? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.planVisibleLine(id: lineID, context: context),
                  line.kind == .task
            else { return nil }

            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let beforeLine = PlanChange.LineState(line, isDeleted: false)
            let task = try line.taskID.flatMap { try taskRepo.task(id: $0) }

            line.markDeleted(at: now, deviceID: deviceID)

            guard let task,
                  try Self.isLonelyTask(task, excludingLineID: line.id, taskRepo: taskRepo, context: context)
            else {
                return (PlanChange(line: beforeLine, task: nil, inboxItem: nil), [.pageLinesChanged])
            }

            let cleanedTitle = try UserText.name(task.title, of: .inboxItem)
            let openInbox = try context.fetch(FetchDescriptor<InboxItem>())
                .visibleDeduplicatedByID()
                .filter { $0.isCompleted == false }
            let inboxItem = InboxItem(
                title: cleanedTitle,
                sortOrder: SortOrderPolicy.after(openInbox.map(\.sortOrder).max()),
                deviceID: deviceID
            )
            let step = UserText.singleLine(line.text)
            let existingNotes = UserText.note(task.notes)
            inboxItem.notes = switch (step.isEmpty ? nil : step, existingNotes) {
            case let (stepText?, notes?): "\(stepText)\n\n\(notes)"
            case let (stepText?, nil): stepText
            case let (nil, notes?): notes
            case (nil, nil): nil
            }
            context.insert(inboxItem)
            task.markDeleted(at: now, deviceID: deviceID)

            return (
                PlanChange(
                    line: beforeLine,
                    task: .init(id: task.id, isDeleted: false),
                    inboxItem: .init(id: inboxItem.id, isDeleted: true)
                ),
                [.pageLinesChanged, .tasksChanged, .inboxChanged]
            )
        }
    }

    /// Applies `change` (Undo / Redo) in one transaction and returns the inverse `PlanChange`.
    func applyPlanChange(
        _ change: PlanChange
    ) throws -> (inverse: PlanChange, events: Set<StoreDomainEvent>)? {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let lineID = change.line.id
            guard let line = try context.fetch(
                FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == lineID })
            ).deduplicatedByID().first else { return nil }

            let inverseLine = PlanChange.LineState(line)
            line.dayKey = change.line.dayKey
            line.startsAt = change.line.startsAt
            line.minutes = change.line.minutes
            line.sortOrder = change.line.sortOrder
            applySoftDeleteState(line, isDeleted: change.line.isDeleted, now: now, deviceID: deviceID)

            var events: Set<StoreDomainEvent> = [.pageLinesChanged]
            let inverseTask = try change.task.flatMap { target in
                let targetID = target.id
                let found = try context.fetch(
                    FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == targetID })
                ).deduplicatedByID().first
                return found.map { task -> PlanChange.SoftDeleteState in
                    events.insert(.tasksChanged)
                    return restoreOrDelete(task, toDeleted: target.isDeleted, now: now, deviceID: deviceID)
                }
            }
            let inverseInbox = try change.inboxItem.flatMap { target in
                let targetID = target.id
                let found = try context.fetch(
                    FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == targetID })
                ).deduplicatedByID().first
                return found.map { item -> PlanChange.SoftDeleteState in
                    events.insert(.inboxChanged)
                    return restoreOrDelete(item, toDeleted: target.isDeleted, now: now, deviceID: deviceID) {
                        $0.isCompleted = false
                        $0.completedAt = nil
                    }
                }
            }
            return (PlanChange(line: inverseLine, task: inverseTask, inboxItem: inverseInbox), events)
        }
    }

    // MARK: - Private Helpers

    private func insertPlannedLine(
        dayKey: String,
        taskID: UUID,
        stepText: String,
        startsAt: Date?,
        minutes: Int?,
        deviceID: String,
        taskRepo: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> PageLine {
        let resolvedMinutes = try resolveStoredMinutes(
            requested: minutes, existing: nil, startsAt: startsAt, taskID: taskID, taskRepo: taskRepo
        )
        let dayLines = try planVisibleLines(dayKey: dayKey, context: context)
        let line = PageLine(
            dayKey: dayKey,
            kind: .task,
            text: UserText.singleLine(stepText),
            taskID: taskID,
            startsAt: startsAt,
            minutes: resolvedMinutes,
            sortOrder: SortOrderPolicy.after(dayLines.map(\.sortOrder).max()),
            deviceID: deviceID
        )
        context.insert(line)
        return line
    }

    private func restoreOrDelete<Model: SoftDeletablePersistentUUIDModel>(
        _ model: Model,
        toDeleted isDeleted: Bool,
        now: Date,
        deviceID: String,
        onRestore: (Model) -> Void = { _ in }
    ) -> PlanChange.SoftDeleteState {
        let previous = PlanChange.SoftDeleteState(id: model.id, isDeleted: model.deletedAt != nil)
        applySoftDeleteState(model, isDeleted: isDeleted, now: now, deviceID: deviceID)
        if !isDeleted { onRestore(model) }
        return previous
    }

    private func applySoftDeleteState<Model: SoftDeletablePersistentUUIDModel>(
        _ model: Model,
        isDeleted: Bool,
        now: Date,
        deviceID: String
    ) {
        if isDeleted {
            model.markDeleted(at: now, deviceID: deviceID)
        } else {
            model.deletedAt = nil
            model.markMutated(at: now, deviceID: deviceID)
        }
    }

    private static func planVisibleLine(id: UUID, context: ModelContext) throws -> PageLine? {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == id }))
            .visibleDeduplicatedByID()
            .first
    }

    private func planVisibleLines(dayKey: String, context: ModelContext) throws -> [PageLine] {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.dayKey == dayKey }))
            .visibleDeduplicatedByID()
            .sorted { ($0.sortOrder, $0.createdAt, $0.id) < ($1.sortOrder, $1.createdAt, $1.id) }
    }

    private func resolveStoredMinutes(
        requested: Int?,
        existing: Int?,
        startsAt: Date?,
        taskID: UUID?,
        taskRepo: SwiftDataTaskRepository
    ) throws -> Int? {
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        guard startsAt != nil else {
            return requested.flatMap { $0 > 0 ? min($0, cap) : nil }
        }
        let estimate = try taskID.flatMap { try taskRepo.task(id: $0)?.estimatedSeconds }
        return TimelineDateMath.resolvedMinutes(requested: requested, existing: existing, taskEstimatedSeconds: estimate)
    }

    private static func isLonelyTask(
        _ task: TaskNode,
        excludingLineID: UUID,
        taskRepo: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> Bool {
        guard task.parentID == nil,
              task.dueAt == nil,
              task.startDayKey?.isEmpty ?? true,
              task.remindAt == nil
        else { return false }

        let taskID = task.id
        if try taskRepo.categoryID(forRootTaskID: taskID) != nil { return false }
        if try !context.fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { $0.parentID == taskID }))
            .visibleDeduplicatedByID().isEmpty { return false }
        if try !context.fetch(FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID }))
            .visibleDeduplicatedByID().isEmpty { return false }
        if try !context.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.taskID == taskID }))
            .visibleDeduplicatedByID().isEmpty { return false }
        if try !context.fetch(FetchDescriptor<TimeSession>(predicate: #Predicate { $0.taskID == taskID }))
            .visibleDeduplicatedByID().isEmpty { return false }
        return try !context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.taskID == taskID }))
            .visibleDeduplicatedByID().contains { $0.id != excludingLineID }
    }
}
