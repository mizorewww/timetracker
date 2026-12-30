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
        let title: String
        var end: Date? { startsAt?.addingTimeInterval(TimeInterval((minutes ?? TimelineDateMath.defaultBlockMinutes) * 60)) }

        init(_ line: PageLine, title: String, isDeleted: Bool? = nil) {
            dayKey = line.dayKey
            startsAt = line.startsAt
            minutes = line.minutes
            sortOrder = line.sortOrder
            self.isDeleted = isDeleted ?? (line.deletedAt != nil)
            text = line.text
            self.title = title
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
    var existingOnDay: Line?

    var isRenamed: Bool { before.title != after.title || before.text != after.text }
}

/// Outcome of creating a planned line: either a line was scheduled/created, or
/// the task is already on that day when no time was specified.
nonisolated enum CreatePlanOutcome: Equatable, Sendable {
    case created(PlanChange)
    case alreadyPlanned(PlanChange.Line)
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

    /// Schedules, moves, resizes, moves across days, unschedules, or renames a task line in one transaction.
    func planLine(lineID: UUID, dayKey: String, startsAt: Date?, minutes: Int?, title: String? = nil) throws -> (change: PlanChange, events: Set<StoreDomainEvent>)? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.visibleLine(id: lineID, context: context), line.kind == .task else { return nil }
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let before = try PlanChange.Line(line, title: Self.lineTitle(line, taskRepo: taskRepo))
            let (events, existingOnDay) = try Self.plan(line, dayKey: dayKey, startsAt: startsAt, minutes: minutes, title: title, in: context)
            guard !events.isEmpty else { return nil }
            let after = try PlanChange.Line(line, title: Self.lineTitle(line, taskRepo: taskRepo))
            return (PlanChange(lineID: line.id, before: before, after: after, existingOnDay: existingOnDay), events)
        }
    }

    /// Applies schedule and optional rename to `line`. On another day the line goes
    /// last. With `oldDayKey`, it is on `dayKey` already and came from there.
    @discardableResult
    static func plan(_ line: PageLine, from oldDayKey: String? = nil, dayKey: String, startsAt: Date?, minutes: Int?, title: String? = nil, in context: ModelContext) throws -> (events: Set<StoreDomainEvent>, existingOnDay: PlanChange.Line?) {
        let now = Date()
        let deviceID = DeviceIdentity.current
        let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let resolvedMinutes = try resolveStoredMinutes(requested: minutes, startsAt: startsAt, taskID: line.taskID, taskRepo: taskRepo)
        var events: Set<StoreDomainEvent> = []
        var existingOnDay: PlanChange.Line?
        var lineChanged = false

        if let title {
            if let liveTask = try line.taskID.flatMap({ try taskRepo.task(id: $0) }) {
                let rename = try applyTaskLineTitle(title, isStep: line.hasCustomStep, clearsEmptyStep: false, to: line, taskID: liveTask.id, taskRepo: taskRepo, now: now)
                if rename.lineChanged { lineChanged = true }
                if rename.taskChanged { events.insert(.tasksChanged) }
            } else {
                let cleaned = UserText.singleLine(title)
                if !cleaned.isEmpty, line.text != cleaned { line.text = cleaned; lineChanged = true }
            }
        }

        let movingDay = oldDayKey ?? line.dayKey != dayKey
        if movingDay || line.startsAt != startsAt || line.minutes != resolvedMinutes {
            if movingDay || (line.startsAt == nil && startsAt != nil) {
                let dayLines = try planVisibleLines(dayKey: dayKey, context: context)
                if movingDay { line.sortOrder = SortOrderPolicy.after(dayLines.filter { $0.id != line.id }.map(\.sortOrder).max()) }
                if let taskID = line.taskID,
                   let existing = existingTaskLine(taskID: taskID, excluding: line.id, in: dayLines)
                {
                    existingOnDay = try PlanChange.Line(existing, title: lineTitle(existing, taskRepo: taskRepo))
                }
            }
            line.dayKey = dayKey
            line.startsAt = startsAt
            line.minutes = resolvedMinutes
            lineChanged = true
        }

        if lineChanged {
            line.markMutated(at: now, deviceID: deviceID)
            events.insert(.pageLinesChanged)
        }
        return (events, existingOnDay)
    }

    /// Another line for `taskID` on the same day, preferring the earliest timed block.
    static func existingTaskLine(taskID: UUID, excluding lineID: UUID? = nil, in dayLines: [PageLine]) -> PageLine? {
        let matches = dayLines.filter { $0.kind == .task && $0.taskID == taskID && $0.id != lineID }
        return matches.min { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
    }

    /// Removes a task line from its day in one transaction and returns a reversible `PlanChange`.
    func removePlannedLine(lineID: UUID) throws -> PlanChange? {
        try session.withFreshMutationContext { context in
            guard let line = try Self.visibleLine(id: lineID, context: context),
                  line.kind == .task
            else { return nil }
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let title = try Self.lineTitle(line, taskRepo: taskRepo)
            let before = PlanChange.Line(line, title: title)
            line.markDeleted(at: Date(), deviceID: deviceID)
            return PlanChange(lineID: line.id, before: before, after: PlanChange.Line(line, title: title))
        }
    }

    /// Creates a planned task line (creating a new task from `title` or linking
    /// an existing `taskID`) in one atomic transaction. Without a start time,
    /// refuses to duplicate a plain task already on `dayKey`.
    func createPlannedLine(
        dayKey: String,
        title: String?,
        taskID: UUID?,
        stepText: String? = nil,
        startsAt: Date?,
        minutes: Int?
    ) throws -> (outcome: CreatePlanOutcome, events: Set<StoreDomainEvent>) {
        try session.withFreshMutationContext { context in
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = [.pageLinesChanged]
            let dayLines = try Self.planVisibleLines(dayKey: dayKey, context: context)
            let cleanedStep = UserText.singleLine(stepText ?? "")

            let resolvedTaskID: UUID
            let taskTitle: String
            var created: PlanChange.Task?
            var existingOnDay: PlanChange.Line?
            if let existingTaskID = taskID {
                guard let existingTask = try taskRepo.task(id: existingTaskID) else {
                    throw StoreScopedInboxMutationError.taskUnavailable
                }
                resolvedTaskID = existingTaskID
                taskTitle = existingTask.title
                if cleanedStep.isEmpty, let startsAt,
                   let unscheduled = dayLines.first(where: { $0.kind == .task && $0.taskID == existingTaskID && $0.startsAt == nil && !$0.hasCustomStep && $0.completedAt == nil })
                {
                    let before = PlanChange.Line(unscheduled, title: taskTitle)
                    let (planEvents, sibling) = try Self.plan(unscheduled, dayKey: dayKey, startsAt: startsAt, minutes: minutes, in: context)
                    return (.created(PlanChange(lineID: unscheduled.id, before: before, after: PlanChange.Line(unscheduled, title: taskTitle), existingOnDay: sibling)), planEvents)
                }
                if let existing = Self.existingTaskLine(taskID: existingTaskID, in: dayLines) {
                    let info = PlanChange.Line(existing, title: taskTitle)
                    if startsAt == nil, cleanedStep.isEmpty { return (.alreadyPlanned(info), []) }
                    existingOnDay = info
                }
            } else {
                let task = try taskRepo.createTask(
                    title: title ?? "",
                    parentID: nil,
                    iconName: TaskVisualPresentation.newTaskSymbolName
                )
                resolvedTaskID = task.id
                taskTitle = task.title
                created = .created(task.id, title: task.title, fromInboxItem: nil)
                events.insert(.tasksChanged)
            }

            let line = try insertPlannedLine(
                dayKey: dayKey,
                dayLines: dayLines,
                taskID: resolvedTaskID,
                stepText: cleanedStep,
                startsAt: startsAt,
                minutes: minutes,
                deviceID: deviceID,
                taskRepo: taskRepo,
                context: context
            )
            var change = Self.insertion(of: line, title: taskTitle, task: created)
            change.existingOnDay = existingOnDay
            return (.created(change), events)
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

            let dayLines = try Self.planVisibleLines(dayKey: dayKey, context: context)
            let line = try insertPlannedLine(
                dayKey: dayKey,
                dayLines: dayLines,
                taskID: task.id,
                stepText: "",
                startsAt: startsAt,
                minutes: minutes,
                deviceID: deviceID,
                taskRepo: taskRepo,
                context: context
            )
            return (
                Self.insertion(of: line, title: task.title, task: .created(task.id, title: task.title, fromInboxItem: item.id)),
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

            let before = PlanChange.Line(line, title: task.title)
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
                    lineID: line.id, before: before, after: PlanChange.Line(line, title: task.title),
                    task: .returnedToInbox(task.id, item: inboxItem.id, title: inboxItem.title, notes: inboxItem.notes)
                ),
                [.pageLinesChanged, .tasksChanged, .inboxChanged]
            )
        }
    }

    /// Puts back what `change` did as one atomic step. Any field modified by
    /// this step must still equal `after`, or the whole step is refused.
    func undoPlanChange(_ change: PlanChange) throws -> Set<StoreDomainEvent> {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let lineID = change.lineID
            guard let line = try context.fetch(
                FetchDescriptor<PageLine>(predicate: #Predicate { $0.id == lineID })
            ).deduplicatedByID().first else { return [] }
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let liveTask = try line.taskID.flatMap { try taskRepo.task(id: $0) }
            let (before, after, current) = (change.before, change.after, PlanChange.Line(line, title: liveTask?.title ?? line.text))
            // A line that was added only goes away again as long as nothing happened to it.
            let isInsertion = before.isDeleted && !after.isDeleted
            let scheduleChanged = isInsertion || before.dayKey != after.dayKey || before.startsAt != after.startsAt
            let minutesChanged = isInsertion || before.minutes != after.minutes
            let textChanged = isInsertion || before.text != after.text
            let titleChanged = before.title != after.title
            guard current.isDeleted == after.isDeleted,
                  !scheduleChanged || (current.dayKey == after.dayKey && current.startsAt == after.startsAt),
                  !minutesChanged || current.minutes == after.minutes,
                  !textChanged || current.text == after.text,
                  !titleChanged || current.title == after.title,
                  !isInsertion || (line.completedAt == nil && liveTask?.completedAt.map { $0 > line.createdAt } != true)
            else { return [] }

            var events: Set<StoreDomainEvent> = []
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

            var lineChanged = false
            if scheduleChanged {
                line.dayKey = before.dayKey
                line.startsAt = before.startsAt
                if current.sortOrder == after.sortOrder { line.sortOrder = before.sortOrder }
                lineChanged = true
            }
            if minutesChanged { line.minutes = before.minutes; lineChanged = true }
            if textChanged { line.text = before.text; lineChanged = true }
            if titleChanged, let taskID = line.taskID, try taskRepo.updateTaskTitle(taskID: taskID, title: before.title, now: now) {
                events.insert(.tasksChanged)
            }
            if before.isDeleted != after.isDeleted {
                line.deletedAt = before.isDeleted ? now : nil
                lineChanged = true
            }
            if lineChanged {
                line.markMutated(at: now, deviceID: deviceID)
                if line.deletedAt != nil { line.deletedAt = line.updatedAt }
                events.insert(.pageLinesChanged)
            }
            return events
        }
    }

    // MARK: - Private Helpers

    private func insertPlannedLine(
        dayKey: String,
        dayLines: [PageLine],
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
        let line = PageLine(
            dayKey: dayKey,
            kind: .task,
            text: stepText,
            taskID: taskID,
            startsAt: startsAt,
            minutes: resolvedMinutes,
            sortOrder: SortOrderPolicy.after(dayLines.map(\.sortOrder).max()),
            deviceID: deviceID
        )
        context.insert(line)
        return line
    }

    private static func lineTitle(_ line: PageLine, taskRepo: SwiftDataTaskRepository) throws -> String {
        try line.taskID.flatMap { try taskRepo.task(id: $0)?.title } ?? line.text
    }

    private static func insertion(of line: PageLine, title: String, task: PlanChange.Task?) -> PlanChange {
        PlanChange(lineID: line.id, before: PlanChange.Line(line, title: title, isDeleted: true), after: PlanChange.Line(line, title: title), task: task)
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
        var created = TaskEditorDraft(parentID: nil)
        created.notes = notes ?? ""
        return try !hasProtectedContent(task, besides: excludingLineID, created: created, context: context)
    }
}
