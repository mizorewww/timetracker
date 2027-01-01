import Foundation

extension TimeTrackerStore {
    func pageLine(id: UUID) -> PageLine? {
        _ = pageLinesRevision
        return pageLineDomainStore.lines.first { $0.id == id }
    }

    /// Planned duration in minutes for a task line using the shared fallback rule.
    func resolvedPlannedMinutes(for line: PageLine) -> Int {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return TimelineDateMath.resolvedMinutes(
            existing: line.minutes,
            taskEstimatedSeconds: line.taskID.flatMap { task(for: $0)?.estimatedSeconds }
        )
    }

    func plannedInterval(for line: PageLine) -> DateInterval? {
        guard line.kind == .task, let startsAt = line.startsAt else { return nil }
        return DateInterval(start: startsAt, duration: TimeInterval(resolvedPlannedMinutes(for: line) * 60))
    }

    /// Why the line cannot go back to the inbox, or nil when it can.
    func inboxReturnObstacle(lineID: UUID) -> String? {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        _ = analyticsRevision
        _ = checklistItems
        guard let modelContext, let result = try? StoreScopedPageLineCommandCoordinator.inboxReturn(ofLine: lineID, in: modelContext)
        else { return AppStrings.localized("undo.refused.itemChanged") }
        guard result.obstacles.isEmpty == false else { return nil }
        guard result.obstacles.contains(.completion) == false else { return AppStrings.localized("timeline.inbox.completed") }
        // A menu has one line for it.
        let names = Set(result.obstacles.map(\.name)), first = result.obstacles.first?.name ?? ""
        return String(format: AppStrings.localized(names.count > 1 ? "timeline.inbox.hasMoreContentFormat" : "timeline.inbox.hasContentFormat"), first)
    }

    /// Visible scheduled task lines intersecting `dayInterval` (including
    /// cross-midnight blocks from adjacent days).
    func scheduledPageLines(overlapping dayInterval: DateInterval) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return pageLineDomainStore.lines.filter { line in
            guard line.kind == .task,
                  isShown(line), isSkipped(line) == false,
                  let interval = plannedInterval(for: line)
            else { return false }
            return min(interval.end, dayInterval.end) > max(interval.start, dayInterval.start)
        }
        .sorted { lhs, rhs in
            let lStart = lhs.startsAt ?? .distantPast
            let rStart = rhs.startsAt ?? .distantPast
            return lStart != rStart
                ? lStart < rStart
                : (lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.sortOrder, rhs.createdAt, rhs.id)
        }
    }

    /// When each task, a repeating one as a whole, still has a place on the timeline from `day` on.
    func plannedLines(from day: Date) -> [UUID: [PageLine]] {
        scheduledPageLines(overlapping: DateInterval(start: day, end: .distantFuture)).reduce(into: [:]) { lines, line in
            guard let taskID = line.taskID, line.startsAt != nil, isPageLineCompleted(line) == false else { return }
            lines[repeatingTaskID(for: taskID), default: []].append(line)
        }
    }

    func unscheduledTaskLines(forDayKey dayKey: String) -> [PageLine] {
        visiblePageLines(forDayKey: dayKey).filter {
            $0.kind == .task && $0.startsAt == nil && ($0.taskID != nil || $0.hasCustomStep) && isSkipped($0) == false
        }
    }

    /// Task lines of earlier days, oldest first, whose task was not planned again since.
    func linesLeftBehind(before dayKey: String) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        let lines = pageLineDomainStore.lines.filter { $0.kind == .task && $0.dayKey.isEmpty == false && isShown($0) }
        let lastDay = Dictionary(lines.compactMap { line in line.taskID.map { (repeatingTaskID(for: $0), line.dayKey) } }, uniquingKeysWith: max)
        return lines
            .filter { $0.dayKey < dayKey && ($0.taskID.flatMap { lastDay[repeatingTaskID(for: $0)] } ?? $0.dayKey) == $0.dayKey }
            .sorted { ($0.dayKey, $0.startsAt ?? .distantFuture, $0.sortOrder, $0.id) < ($1.dayKey, $1.startsAt ?? .distantFuture, $1.sortOrder, $1.id) }
    }

    /// The open tasks of a day that are not in it yet: those due, on the current day also those due before, and
    /// the repeating ones that have the day. Of a repeating one it is the day that is to be done, or on a day to
    /// come the task that repeats itself.
    func openTasksToPlan(on dayInterval: DateInterval, now: Date = Date()) -> [TaskNode] {
        _ = taskReadModelRevision
        let dayKey = TaskRecurrenceDayKey.value(for: dayInterval.start, timeZone: .current)
        let isToCome = dayInterval.start > now
        let dueFrom = isToCome == false && now < dayInterval.end ? .distantPast : dayInterval.start
        let lines = scheduledPageLines(overlapping: dayInterval) + unscheduledTaskLines(forDayKey: dayKey)
        // A repeating task and its day are one.
        var seen = Set(lines.compactMap { $0.taskID.map(repeatingTaskID) })
        let recurrence = taskDomainStore.recurrence
        // A day of a repeating task stands where the task itself does on the days to come.
        func place(_ task: TaskNode) -> (Date, Double, String, UUID) {
            let kept = self.task(for: repeatingTaskID(for: task.id)) ?? task
            return (dueDate(of: task, on: dayKey) ?? .distantFuture, kept.sortOrder, kept.title, kept.id)
        }
        return tasks.compactMap { task -> TaskNode? in
            guard visibleTaskIDs.contains(task.id) else { return nil }
            let day = recurrence.day(of: task.id, on: dayKey)
            if isToCome, case .refused(_, .futureDay) = day { return recurrence.isRepeating(task.id) ? task : nil }
            // Skipped is settled, as done is: no earlier day takes its place.
            if case .refused(_, .skippedDay) = day { return nil }
            // What the day itself has, or else the latest that is still to be done.
            let actionTask: TaskNode = if case let .task(id) = day, let own = self.task(for: id) {
                own
            } else {
                rowActionTarget(for: task).actionTask
            }
            guard actionTask.isCompleted == false, isSkipped(actionTask) == false,
                  recurrence.occurrence(ofTask: actionTask.id)?.occurrenceDayKey == dayKey
                  || dueDate(of: actionTask, on: dayKey).map({ $0 >= dueFrom && $0 < dayInterval.end }) == true
            else { return nil }
            return isToCome ? task : actionTask
        }
        .sorted { place($0) < place($1) }
        .filter { seen.insert(repeatingTaskID(for: $0.id)).inserted }
    }

    /// The one rule for when a task is due. The due date of a repeating one goes along with each of its days. Without a
    /// `dayKey` it is that of the latest day, or of the first to come.
    func dueDate(of task: TaskNode, on dayKey: String? = nil) -> Date? {
        let repeating = self.task(for: repeatingTaskID(for: task.id)) ?? task
        if let dueAt = task.dueAt, task.id != repeating.id { return dueAt }
        return repeating.dueAt.map { dueDate($0, of: task, on: dayKey) }
    }

    /// What the due date of the repeating task is on a day of it.
    func dueDate(_ dueAt: Date, of task: TaskNode, on dayKey: String? = nil) -> Date {
        let recurrence = taskDomainStore.recurrence, repeating = self.task(for: repeatingTaskID(for: task.id)) ?? task
        guard let schedule = recurrence.rule(ofRepeating: repeating.id).flatMap(TaskRecurrenceSchedule.init(rule:)) else { return dueAt }
        let day = recurrence.occurrence(ofTask: task.id)?.occurrenceDayKey ?? dayKey.flatMap(schedule.latestOccurrence(onOrBefore:))
            ?? recurrence.latestOccurrence(of: repeating.id)?.occurrenceDayKey
            ?? schedule.occurrenceDayKeys(startingFrom: TaskAttributeFormatter.todayDayKey()).first { _ in true }
        return day.flatMap { schedule.date(dueAt, on: $0) } ?? dueAt
    }

    /// The next reminder of a repeating task, as it is given on each day that is not done or skipped, or that of any other task.
    func reminderDate(of task: TaskNode, now: Date = Date()) -> Date? {
        let recurrence = taskDomainStore.recurrence, repeating = self.task(for: repeatingTaskID(for: task.id)) ?? task
        guard let remindAt = repeating.remindAt,
              let schedule = recurrence.rule(ofRepeating: repeating.id).flatMap(TaskRecurrenceSchedule.init(rule:))
        else {
            return task.remindAt
        }
        let firstDay = max(TaskAttributeFormatter.todayDayKey(now: now), TaskRecurrenceDayKey.value(for: remindAt, timeZone: schedule.timeZone))
        for dayKey in schedule.occurrenceDayKeys(startingFrom: firstDay).prefix(400) {
            guard let date = schedule.time(of: remindAt, on: dayKey), date > now else { continue }
            switch recurrence.day(of: repeating.id, on: dayKey) {
            case .refused(_, .skippedDay): continue
            case let .task(id) where self.task(for: id)?.isCompleted == true: continue
            default: return date
            }
        }
        return remindAt
    }

    func countdownEvents(on day: Date, calendar: Calendar = .current) -> [CountdownEvent] {
        countdownEvents.filter { calendar.isDate($0.date, inSameDayAs: day) }
    }

    // MARK: - Reversible Plan Commands

    private func requireDay(_ dayKey: String, of taskID: UUID?) throws {
        if let skip = taskID.flatMap({ skip(of: $0, on: dayKey) }) { throw SkippedDayError(skip: skip) }
    }

    @discardableResult
    func planPageLine(
        lineID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?,
        title: String? = nil
    ) throws -> PlanChange? {
        if let line = pageLine(id: lineID), startsAt != nil && startsAt != line.startsAt || dayKey != line.dayKey {
            try requireDay(dayKey, of: line.taskID)
        }
        return try performStoreCommand(eventsForOutcome: { $0?.events ?? [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).planLine(
                lineID: lineID, dayKey: dayKey, startsAt: startsAt, minutes: minutes, title: title
            )
        }?.change
    }

    @discardableResult
    func createPlannedPageLine(
        dayKey: String,
        title: String?,
        taskID: UUID?,
        stepText: String? = nil,
        startsAt: Date?,
        minutes: Int?
    ) throws -> CreatePlanOutcome {
        try requireDay(dayKey, of: taskID)
        return try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).createPlannedLine(
                dayKey: dayKey, title: title, taskID: taskID, stepText: stepText, startsAt: startsAt, minutes: minutes
            )
        }.outcome
    }

    @discardableResult
    func scheduleInboxItemOnTimeline(
        itemID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?,
        titleOverride: String? = nil
    ) throws -> PlanChange {
        try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).scheduleInboxItem(
                itemID: itemID, dayKey: dayKey, startsAt: startsAt, minutes: minutes, titleOverride: titleOverride
            )
        }.change
    }

    @discardableResult
    func removePlannedPageLine(lineID: UUID) throws -> PlanChange? {
        try performStoreCommand(eventsForOutcome: { $0 != nil ? [.pageLinesChanged] : [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).removePlannedLine(lineID: lineID)
        }
    }

    @discardableResult
    func returnPageLineToInbox(lineID: UUID) throws -> PlanChange? {
        try performStoreCommand(eventsForOutcome: { $0?.events ?? [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).returnLineToInbox(lineID: lineID)
        }?.change
    }

    /// False when nothing of `change` was left to take back.
    func undoPlanChange(_ change: PlanChange) throws -> Bool {
        try !performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).undoPlanChange(change)
        }.isEmpty
    }
}

/// Nothing can be planned on a skipped day before that is taken back.
struct SkippedDayError: Error {
    let skip: TaskOccurrenceSkip
}

private extension TaskContent {
    var name: String {
        let key = switch self {
        case .completion: "editor.checklist.state.completed"
        case .parent: "timeline.inbox.content.parent"
        case .category: "analytics.group.category"
        case .records: "settings.timeRecords"
        case .page: "timeline.inbox.content.page"
        case .plans: "timeline.inbox.content.plans"
        case .subtasks: "task.detail.children"
        case .notes: "editor.task.notes"
        case .estimate: "task.attr.estimate"
        case .startDay: "task.attr.start"
        case .due: "task.attr.due"
        case .reminder: "task.attr.remind"
        case .checklist: "editor.checklist.title"
        case .quantity: "task.attr.quantity"
        case .recurrence: "timeline.inbox.content.repeat"
        }
        return AppStrings.localized(key).lowercased(with: AppStrings.resolvedLocale)
    }
}
