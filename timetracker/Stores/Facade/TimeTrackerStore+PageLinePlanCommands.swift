import Foundation

extension TimeTrackerStore {
    func pageLine(id: UUID) -> PageLine? {
        _ = pageLinesRevision
        return pageLineDomainStore.lines.first { $0.id == id }
    }

    /// Planned duration in minutes for a task line: explicit `line.minutes`,
    /// else task estimate, else 30 minutes.
    func resolvedPlannedMinutes(for line: PageLine) -> Int {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        if let minutes = line.minutes, minutes > 0 { return minutes }
        if let taskID = line.taskID, let seconds = task(for: taskID)?.estimatedSeconds, seconds > 0 {
            return max(1, seconds / 60)
        }
        return TimelineDateMath.defaultBlockMinutes
    }

    func plannedInterval(for line: PageLine) -> DateInterval? {
        guard line.kind == .task, let startsAt = line.startsAt else { return nil }
        return DateInterval(start: startsAt, duration: TimeInterval(resolvedPlannedMinutes(for: line) * 60))
    }

    /// Whether returning `lineID` to Inbox creates an InboxItem and deletes the
    /// task (lonely task) instead of merely removing the schedule line.
    func canReturnLineToInbox(lineID: UUID) -> Bool {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        _ = analyticsRevision
        _ = checklistItems
        guard let line = pageLineDomainStore.lines.first(where: { $0.id == lineID }),
              let taskID = line.taskID,
              let task = taskByID[taskID]
        else { return false }

        let connections = PlanTaskReturnPolicy.Connections(
            hasCategory: taskCategoryIDByRootTaskID[taskID] != nil,
            hasChildren: !(childrenByParentID[taskID]?.isEmpty ?? true),
            hasChecklist: !checklistDomainStore.items(for: taskID).isEmpty,
            hasRecords: !(ledgerDomainStore.segmentIDsByTaskID[taskID]?.isEmpty ?? true)
                || ledgerDomainStore.taskIDBySessionID.values.contains(taskID),
            hasOtherLines: pageLineDomainStore.lines.contains { $0.taskID == taskID && $0.id != lineID }
        )
        return PlanTaskReturnPolicy.isLonely(task, connections: connections)
    }

    /// Visible scheduled task lines intersecting `dayInterval` (including
    /// cross-midnight blocks from adjacent days).
    func scheduledPageLines(overlapping dayInterval: DateInterval) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return pageLineDomainStore.lines.filter { line in
            guard line.kind == .task,
                  line.taskID.map({ taskByID[$0] != nil }) ?? true,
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

    func unscheduledTaskLines(forDayKey dayKey: String) -> [PageLine] {
        visiblePageLines(forDayKey: dayKey).filter {
            $0.kind == .task && $0.startsAt == nil && ($0.taskID != nil || $0.hasCustomStep)
        }
    }

    func dueTasks(on dayInterval: DateInterval) -> [TaskNode] {
        _ = taskReadModelRevision
        return tasks.filter { task in
            visibleTaskIDs.contains(task.id)
                && task.isCompleted == false
                && task.dueAt.map { $0 >= dayInterval.start && $0 < dayInterval.end } == true
        }
        .sorted { ($0.dueAt ?? .distantFuture, $0.sortOrder, $0.title, $0.id) < ($1.dueAt ?? .distantFuture, $1.sortOrder, $1.title, $1.id) }
    }

    func countdownEvents(on day: Date, calendar: Calendar = .current) -> [CountdownEvent] {
        countdownEvents.filter { calendar.isDate($0.date, inSameDayAs: day) }
    }

    // MARK: - Reversible Plan Commands

    @discardableResult
    func planPageLine(
        lineID: UUID,
        dayKey: String,
        startsAt: Date?,
        minutes: Int?
    ) throws -> PlanChange? {
        try performStoreCommand(eventsForOutcome: { $0 != nil ? [.pageLinesChanged] : [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).planLine(
                lineID: lineID, dayKey: dayKey, startsAt: startsAt, minutes: minutes
            )
        }
    }

    @discardableResult
    func createPlannedPageLine(
        dayKey: String,
        title: String?,
        taskID: UUID?,
        stepText: String? = nil,
        startsAt: Date?,
        minutes: Int?
    ) throws -> PlanChange {
        try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).createPlannedLine(
                dayKey: dayKey, title: title, taskID: taskID, stepText: stepText, startsAt: startsAt, minutes: minutes
            )
        }.change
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
    func returnPageLineToInbox(lineID: UUID) throws -> PlanChange? {
        try performStoreCommand(eventsForOutcome: { $0?.events ?? [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).returnLineToInbox(lineID: lineID)
        }?.change
    }

    @discardableResult
    func applyPlanChange(_ change: PlanChange) throws -> PlanChange? {
        try performStoreCommand(eventsForOutcome: { $0?.events ?? [] }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).applyPlanChange(change)
        }?.inverse
    }
}
