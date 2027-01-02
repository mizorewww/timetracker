import UIKit

/// Shared section builders for Today's supplementary blocks (Quick Start,
/// collapsible Day Records, Countdowns) shown below the diary document.
@MainActor
final class HomeSupplementarySectionsBuilder {
    private let context: SceneContext
    /// Keeps Quick Start rows stable while the page is on screen.
    private var quickStartCache: (pinnedIDs: [UUID], taskIDs: [UUID])?

    private var store: TimeTrackerStore {
        context.store
    }

    init(context: SceneContext) {
        self.context = context
    }

    func resetQuickStartCache() {
        quickStartCache = nil
    }

    /// Builds Quick Start (today without task lines only), Day Records (not on future days),
    /// and Countdowns using one shared rule for both narrow and wide layouts.
    func sections(
        for day: Date,
        snapshot: TodaySnapshot,
        hasTaskLines: Bool,
        quickStartLimit: Int,
        isRecordsExpanded: Bool,
        presenter: UIViewController,
        backgroundColor: UIColor? = nil,
        onToggleRecords: @escaping () -> Void
    ) -> [ListSection] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let targetDay = calendar.startOfDay(for: day)
        var result: [ListSection] = []
        let isToday = targetDay == today
        if isToday, hasTaskLines == false {
            result.append(quickStartSection(limit: quickStartLimit, presenter: presenter, backgroundColor: backgroundColor))
        }
        if targetDay <= today {
            result.append(recordsSection(
                on: targetDay,
                snapshot: snapshot,
                isExpanded: isRecordsExpanded,
                presenter: presenter,
                backgroundColor: backgroundColor,
                onToggle: onToggleRecords
            ))
        }
        if let countdowns = countdownsSection(on: targetDay, showsDaysLeft: isToday, backgroundColor: backgroundColor) {
            result.append(countdowns)
        }
        return result
    }

    func quickStartSection(limit: Int, presenter: UIViewController, backgroundColor: UIColor? = nil) -> ListSection {
        let tasks = quickStartTasks(limit: limit)
        let rows = tasks.map { task -> ListRow in
            let timerKind = store.timerActionKind(for: task)
            var row = ListRow.task(
                TaskRowContent(
                    identity: store.taskIdentityPresentation(for: task),
                    timer: .init(kind: timerKind),
                    accessibilityValue: timerKind == .stop ? AppStrings.localized("status.running") : nil,
                    accessibilityHint: timerKind.accessibilityHint
                ),
                id: "quickStart.\(task.id)",
                minimumHeight: Theme.timerCardHeight,
                actions: TaskActions(task: task, context: context, presenter: presenter),
                onTimer: { [context] in context.toggleTimer(for: task.id) },
                onSelect: { [context] in
                    TaskTimerButton.playFeedback()
                    context.toggleTimer(for: task.id)
                }
            )
            row.menu.insert(
                RowAction(title: AppStrings.localized("page.menu.openTask"), symbol: "arrow.up.forward.square") { [store] in
                    store.openTaskDetail(task.id, in: .today)
                },
                at: 0
            )
            return row
        }
        let edit = store.visibleTaskCount == 0 ? ListRow.button(id: "quickStart.newTask", title: AppStrings.newTask, symbol: "plus") { [context] in
            context.presentationRouter.presentNewTask(using: context.store)
        } : ListRow.button(
            id: "quickStart.edit",
            title: AppStrings.localized("quickStart.edit"),
            symbol: "slider.horizontal.3"
        ) { [context] in
            context.presentationRouter.present(
                .quickStartEditor(selectedIDs: context.store.quickStartTaskIDs)
            )
        }
        return ListSection(
            id: "quickStart",
            headerConfiguration: SectionHeaderView.configuration(title: AppStrings.quickStart),
            footer: tasks.isEmpty ? AppStrings.localized("quickStart.empty.description") : nil,
            rows: rows + [edit],
            backgroundColor: backgroundColor,
            separatesRows: true
        )
    }

    func recordsSection(
        on day: Date,
        snapshot: TodaySnapshot,
        isExpanded: Bool,
        presenter: UIViewController,
        backgroundColor: UIColor? = nil,
        onToggle: @escaping () -> Void
    ) -> ListSection {
        let title: String = if snapshot.metrics.wallSeconds > 0 {
            String(
                format: AppStrings.localized("today.records.titleWithDurationFormat"),
                DurationFormatter.compact(snapshot.metrics.wallSeconds)
            )
        } else {
            AppStrings.localized("today.records.title")
        }
        var rows: [ListRow] = []
        if isExpanded {
            rows = snapshot.rows.compactMap { entry -> ListRow? in
                guard let segment = snapshot.segmentByID[entry.id] else { return nil }
                return .segmentRecord(
                    id: "record.\(entry.id.uuidString)",
                    segment: segment,
                    entry: entry,
                    context: context,
                    presenter: presenter
                ) { [store] in store.openTaskDetail($0, in: .today) }
            }
            if rows.isEmpty {
                rows = [.text(
                    id: "timeline.empty",
                    title: AppStrings.localized("today.records.empty"),
                    subtitle: AppStrings.localized("empty.noTodaySegments.description"),
                    symbol: "clock"
                )]
            }
            rows.append(.addTime(on: day, context: context))
        }
        return ListSection(
            id: "records",
            headerConfiguration: DisclosureHeaderView.configuration(
                title: title,
                isExpanded: isExpanded,
                identifier: "home.records.disclosure",
                onToggle: onToggle
            ),
            footer: isExpanded ? remark(onSumOf: snapshot) : nil,
            rows: rows,
            backgroundColor: backgroundColor
        )
    }

    /// Why the time of the day is not what its records add up to.
    private func remark(onSumOf snapshot: TodaySnapshot) -> String? {
        let total = snapshot.metrics
        let minutes = snapshot.rows.reduce(0) { $0 + Int($1.interval.duration) / 60 }, overlap = total.overlapSeconds / 60
        return [
            overlap > 0
                ? String(format: AppStrings.localized("today.records.overlapFormat"), DurationFormatter.compact(total.overlapSeconds)) : nil,
            minutes - overlap != total.wallSeconds / 60 ? AppStrings.localized("today.records.rounding") : nil,
        ].compactMap(\.self).joined().nilIfEmpty
    }

    /// What is over by `day` is left out. On the page of another day only the dates: how far away they are
    /// would be read from today or from that day.
    private func countdownsSection(on day: Date, showsDaysLeft: Bool, backgroundColor: UIColor? = nil) -> ListSection? {
        let events = store.countdownEvents.filter { $0.date >= day }
        guard events.isEmpty == false else { return nil }
        return ListSection(
            id: "countdown",
            headerConfiguration: SectionHeaderView.configuration(title: AppStrings.localized("settings.countdown")),
            rows: events.map { event in
                .detail(id: "countdown.\(event.id)", DetailRow(
                    icon: .init(symbol: "calendar", tint: .systemPurple),
                    title: event.title,
                    lines: [.caption(event.date.formatted(.dateTime.year().month(.wide).day()))],
                    value: showsDaysLeft ? TimeDisplayFormatter.countdown(to: event.date) : nil
                ))
            },
            backgroundColor: backgroundColor
        )
    }

    private func quickStartTasks(limit: Int) -> [TaskNode] {
        let suggested = store.quickStartTasks(limit: limit)
        let pinnedIDs = store.quickStartTaskIDs
        if let quickStartCache, quickStartCache.pinnedIDs == pinnedIDs {
            // Keep surviving tasks in their existing slots; only vacated slots take replacements.
            // Two days of one task are its latest day now.
            var seen = Set<UUID>()
            let previousIDs = quickStartCache.taskIDs.map(store.latestTaskID(for:)).filter { seen.insert($0).inserted }
            let stillAvailable = previousIDs.filter { id in
                store.task(for: id).map(store.isTaskAvailableForTracking) == true
            }
            let needed = max(0, suggested.count - stillAvailable.count)
            let additions = suggested.map(\.id)
                .filter { stillAvailable.contains($0) == false }
                .prefix(needed)
            let targetIDs = Array(stillAvailable.prefix(suggested.count)) + additions
            let orderedIDs = targetIDs.keepingPlaces(of: previousIDs)
            self.quickStartCache = (pinnedIDs, orderedIDs)
            return orderedIDs.compactMap(store.task(for:))
        }
        quickStartCache = (pinnedIDs, suggested.map(\.id))
        return suggested
    }
}
