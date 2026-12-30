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
    /// what was chosen -> task estimate -> 30 min default.
    static func resolvedMinutes(
        existing: Int? = nil,
        taskEstimatedSeconds: Int?
    ) -> Int {
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        if let existing, existing > 0 { return min(existing, cap) }
        if let seconds = taskEstimatedSeconds, seconds > 0 { return min(max(1, seconds / 60), cap) }
        return defaultBlockMinutes
    }

    /// Moves `date` onto `targetDay` preserving local wall-clock hour/minute/second
    /// via Calendar so DST transitions never drift or drop a skipped hour.
    static func movingTimeOfDay(
        _ date: Date,
        toDay targetDay: Date,
        calendar: Calendar = .current
    ) -> Date {
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        return calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: targetDay,
            matchingPolicy: .nextTimePreservingSmallerComponents
        ) ?? calendar.startOfDay(for: targetDay)
    }

    /// Snaps `date` to the nearest `stepMinutes` boundary inside `dayInterval`.
    static func snapped(
        _ date: Date,
        within dayInterval: DateInterval,
        stepMinutes: Int = snapStepMinutes,
        allowsEnd: Bool = false
    ) -> Date {
        let step = TimeInterval(stepMinutes * 60)
        let snapped = (date.timeIntervalSince(dayInterval.start) / step).rounded() * step
        let upper = allowsEnd ? dayInterval.duration : max(0, dayInterval.duration - step)
        return dayInterval.start.addingTimeInterval(min(max(0, snapped), upper))
    }

    /// Snaps `date` up (ceiling) to the next `stepMinutes` boundary.
    static func snappedUp(_ date: Date, stepMinutes: Int = snapStepMinutes) -> Date {
        let step = TimeInterval(stepMinutes * 60)
        return Date(timeIntervalSinceReferenceDate: ceil(date.timeIntervalSinceReferenceDate / step) * step)
    }
}

/// What one planning command changed, so undo can put back that and nothing else.
nonisolated struct PlanChange: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let dayKey: String
        let startsAt: Date?
        let minutes: Int?
        let sortOrder: Double
        let isDeleted: Bool
        let text: String

        init(_ line: PageLine, isDeleted: Bool? = nil) {
            dayKey = line.dayKey
            startsAt = line.startsAt
            minutes = line.minutes
            sortOrder = line.sortOrder
            self.isDeleted = isDeleted ?? (line.deletedAt != nil)
            text = line.text
        }
    }

    enum Task: Equatable, Sendable {
        case created(UUID, title: String, fromInboxItem: UUID?)
        case returnedToInbox(UUID, item: UUID, title: String, notes: String?)
    }

    let lineID: UUID
    let before: Line
    let after: Line
    var task: Task?
}

extension StoreScopedPageLineCommandCoordinator {
    /// Whether the line's task can go back to the inbox. The command and the UI ask this same question.
    static func canReturnLineToInbox(lineID: UUID, in context: ModelContext) throws -> Bool {
        let taskRepo = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
        return try returnableLine(id: lineID, taskRepo: taskRepo, context: context) != nil
    }

    private static func returnableLine(
        id: UUID,
        taskRepo: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> (line: PageLine, task: TaskNode)? {
        guard let line = try visibleLine(id: id, context: context),
              line.kind == .task,
              line.hasCustomStep == false || line.completedAt == nil,
              let task = try line.taskID.flatMap({ try taskRepo.task(id: $0) }),
              try isLonelyTask(task, excludingLineID: line.id, notes: task.notes, taskRepo: taskRepo, context: context)
        else { return nil }
        return (line, task)
    }

    /// Schedules, moves, resizes, moves across days, or unschedules a task line.
    func planLine(
        lineID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?
    ) throws -> PlanChange? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.visibleLine(id: lineID, context: context),
                  line.kind == .task
            else { return nil }

            let before = PlanChange.Line(line)
            guard try Self.plan(line, dayKey: dayKey, startsAt: startsAt, minutes: minutes, in: context) else { return nil }
            return PlanChange(lineID: line.id, before: before, after: PlanChange.Line(line))
        }
    }

    /// Returns whether anything changed. On another day the line goes last.
    @discardableResult
    static func plan(_ line: PageLine, dayKey: String, startsAt: Date?, minutes: Int?, in context: ModelContext) throws -> Bool {
        let deviceID = DeviceIdentity.current
        let resolvedMinutes = try resolveStoredMinutes(
            requested: minutes,
            startsAt: startsAt,
            taskID: line.taskID,
            taskRepo: SwiftDataTaskRepository(context: context, deviceID: deviceID)
        )
        guard line.dayKey != dayKey || line.startsAt != startsAt || line.minutes != resolvedMinutes else { return false }

        if line.dayKey != dayKey {
            let targetLines = try planVisibleLines(dayKey: dayKey, context: context)
            line.sortOrder = SortOrderPolicy.after(targetLines.map(\.sortOrder).max())
        }
        line.dayKey = dayKey
        line.startsAt = startsAt
        line.minutes = resolvedMinutes
        line.markMutated(at: Date(), deviceID: deviceID)
        return true
    }

    /// Removes a task line from its day in one transaction and returns a reversible `PlanChange`.
    func removePlannedLine(lineID: UUID) throws -> PlanChange? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.visibleLine(id: lineID, context: context),
                  line.kind == .task
            else { return nil }
            let before = PlanChange.Line(line)
            line.markDeleted(at: Date(), deviceID: DeviceIdentity.current)
            return PlanChange(lineID: line.id, before: before, after: PlanChange.Line(line))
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
            var created: PlanChange.Task?
            if let existingTaskID = taskID {
                guard try taskRepo.task(id: existingTaskID) != nil else {
                    throw StoreScopedInboxMutationError.taskUnavailable
                }
                resolvedTaskID = existingTaskID
            } else {
                let task = try taskRepo.createTask(
                    title: title ?? "",
                    parentID: nil,
                    iconName: TaskVisualPresentation.newTaskSymbolName
                )
                resolvedTaskID = task.id
                created = .created(task.id, title: task.title, fromInboxItem: nil)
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
            return (Self.insertion(of: line, task: created), events)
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
                Self.insertion(of: line, task: .created(task.id, title: task.title, fromInboxItem: item.id)),
                [.inboxChanged, .tasksChanged, .pageLinesChanged]
            )
        }
    }

    /// Turns a task that has nothing but this line back into an inbox item. The
    /// step of the day goes into its notes. Any other task stays where it is.
    func returnLineToInbox(
        lineID: UUID
    ) throws -> (change: PlanChange, events: Set<StoreDomainEvent>)? {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            guard let (line, task) = try Self.returnableLine(id: lineID, taskRepo: taskRepo, context: context) else { return nil }

            let before = PlanChange.Line(line)
            line.markDeleted(at: now, deviceID: deviceID)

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
                    lineID: line.id, before: before, after: PlanChange.Line(line),
                    task: .returnedToInbox(task.id, item: inboxItem.id, title: inboxItem.title, notes: inboxItem.notes)
                ),
                [.pageLinesChanged, .tasksChanged, .inboxChanged]
            )
        }
    }

    /// Puts back what `change` did. Whatever was edited afterwards stays as it is: a line
    /// that was added, or a task that changed places with an inbox item, is only taken
    /// away again as long as nothing happened to it. Returns no events if nothing was put back.
    func undoPlanChange(_ change: PlanChange) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let lineID = change.lineID
            guard let line = try context.fetch(
                FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == lineID })
            ).deduplicatedByID().first else { return [] }
            let (before, after, current) = (change.before, change.after, PlanChange.Line(line))
            guard current.isDeleted == after.isDeleted else { return [] }

            var events: Set<StoreDomainEvent> = []
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            if before.isDeleted, !after.isDeleted {
                let task = try line.taskID.flatMap { try taskRepo.task(id: $0) }
                guard current.dayKey == after.dayKey, current.startsAt == after.startsAt,
                      current.minutes == after.minutes, current.text == after.text, line.completedAt == nil,
                      task?.completedAt.map({ $0 > line.createdAt }) != true
                else { return [] }
            }
            switch change.task {
            case let .created(taskID, title, itemID):
                let item = try itemID.flatMap { try Self.inboxItem(id: $0, context: context) }
                guard let task = try taskRepo.task(id: taskID), task.title == title, (itemID == nil) == (item?.deletedAt == nil),
                      try Self.isLonelyTask(
                          task, excludingLineID: lineID, notes: item?.notes, taskRepo: taskRepo, context: context
                      )
                else { return [] }
                if let item {
                    restore(item, now: now, deviceID: deviceID)
                    events.insert(.inboxChanged)
                }
                task.markDeleted(at: now, deviceID: deviceID)
                events.insert(.tasksChanged)
            case let .returnedToInbox(taskID, itemID, title, notes):
                guard let item = try Self.inboxItem(id: itemID, context: context), item.deletedAt == nil,
                      item.isCompleted == false, item.title == title, item.notes == notes,
                      let task = try context.fetch(
                          FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == taskID })
                      ).deduplicatedByID().first
                else { return [] }
                item.markDeleted(at: now, deviceID: deviceID)
                restore(task, now: now, deviceID: deviceID)
                events.formUnion([.inboxChanged, .tasksChanged])
            case nil: break
            }

            var changed = false
            // The day and the time say where the line is, so they only go back together.
            if before.dayKey != after.dayKey || before.startsAt != after.startsAt,
               current.dayKey == after.dayKey, current.startsAt == after.startsAt
            {
                line.dayKey = before.dayKey
                line.startsAt = before.startsAt
                if current.sortOrder == after.sortOrder { line.sortOrder = before.sortOrder }
                changed = true
            }
            if before.minutes != after.minutes, current.minutes == after.minutes {
                line.minutes = before.minutes
                changed = true
            }
            if before.isDeleted != after.isDeleted {
                line.deletedAt = before.isDeleted ? now : nil
                changed = true
            }
            guard changed else { return events }
            line.markMutated(at: now, deviceID: deviceID)
            if line.deletedAt != nil { line.deletedAt = line.updatedAt }
            return events.union([.pageLinesChanged])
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
        let resolvedMinutes = try Self.resolveStoredMinutes(
            requested: minutes, startsAt: startsAt, taskID: taskID, taskRepo: taskRepo
        )
        let dayLines = try Self.planVisibleLines(dayKey: dayKey, context: context)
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

    private static func insertion(of line: PageLine, task: PlanChange.Task?) -> PlanChange {
        PlanChange(lineID: line.id, before: PlanChange.Line(line, isDeleted: true), after: PlanChange.Line(line), task: task)
    }

    private func restore(_ model: some SoftDeletablePersistentUUIDModel, now: Date, deviceID: String) {
        model.deletedAt = nil
        model.markMutated(at: now, deviceID: deviceID)
    }

    private static func inboxItem(id: UUID, context: ModelContext) throws -> InboxItem? {
        try context.fetch(FetchDescriptor<InboxItem>(predicate: #Predicate { $0.id == id })).deduplicatedByID().first
    }

    private static func planVisibleLines(dayKey: String, context: ModelContext) throws -> [PageLine] {
        try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.dayKey == dayKey }))
            .visibleDeduplicatedByID()
            .sorted { ($0.sortOrder, $0.createdAt, $0.id) < ($1.sortOrder, $1.createdAt, $1.id) }
    }

    private static func resolveStoredMinutes(
        requested: Int?,
        startsAt: Date?,
        taskID: UUID?,
        taskRepo: SwiftDataTaskRepository
    ) throws -> Int? {
        let cap = TaskEstimatePolicy.minuteRange.upperBound
        guard startsAt != nil else {
            return requested.flatMap { $0 > 0 ? min($0, cap) : nil }
        }
        let estimate = try taskID.flatMap { try taskRepo.task(id: $0)?.estimatedSeconds }
        return TimelineDateMath.resolvedMinutes(existing: requested, taskEstimatedSeconds: estimate)
    }

    /// Open, and nothing would be lost with it but this line and `notes`.
    private static func isLonelyTask(
        _ task: TaskNode,
        excludingLineID: UUID,
        notes: String?,
        taskRepo: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> Bool {
        guard task.isCompleted == false, task.parentID == nil,
              try taskRepo.categoryID(forRootTaskID: task.id) == nil
        else { return false }
        return try !hasProtectedContent(task, besides: excludingLineID, notes: notes, context: context)
    }
}
