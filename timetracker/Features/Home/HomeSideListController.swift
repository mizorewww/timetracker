import UIKit

/// Shared section builders for Today's supplementary blocks (Quick Start,
/// collapsible Day Records, Countdowns) used both below the document on iPhone
/// and in the side column on wide iPad/Mac layouts.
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
        if calendar.isDate(targetDay, inSameDayAs: today), hasTaskLines == false {
            result.append(quickStartSection(limit: quickStartLimit, presenter: presenter, backgroundColor: backgroundColor))
        }
        if targetDay <= today {
            result.append(recordsSection(
                snapshot: snapshot,
                isExpanded: isRecordsExpanded,
                presenter: presenter,
                backgroundColor: backgroundColor,
                onToggle: onToggleRecords
            ))
        }
        if let countdowns = countdownsSection(backgroundColor: backgroundColor) {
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
                actions: TaskActions(task: task, context: context, presenter: presenter),
                onTimer: { [context] in context.toggleTimer(for: task) },
                onStartAlongside: { [context] in context.start(task, alongside: true) },
                onSelect: { [context] in
                    TaskTimerButton.playFeedback()
                    context.toggleTimer(for: task)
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
        let edit = ListRow.button(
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
            backgroundColor: backgroundColor
        )
    }

    func recordsSection(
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
            } else {
                rows.insert(ListRow(id: "timeline.chart", configuration: { [context] _ in
                    ViewConfiguration<TimelineChartView> { chart in
                        chart.configure(snapshot.timeline) {
                            context.presentationRouter.presentEditSegment($0, using: context.store)
                        }
                        chart.accessibilityIdentifier = "home.timeline.chart"
                    }
                }), at: 0)
            }
        }
        return ListSection(
            id: "records",
            headerConfiguration: DisclosureHeaderView.configuration(
                title: title,
                isExpanded: isExpanded,
                identifier: "home.records.disclosure",
                onToggle: onToggle
            ),
            rows: rows,
            backgroundColor: backgroundColor
        )
    }

    func countdownsSection(backgroundColor: UIColor? = nil) -> ListSection? {
        let events = store.countdownEvents
        guard events.isEmpty == false else { return nil }
        return ListSection(
            id: "countdown",
            headerConfiguration: SectionHeaderView.configuration(title: AppStrings.localized("settings.countdown")),
            rows: events.map { event in
                .detail(id: "countdown.\(event.id)", DetailRow(
                    icon: .init(symbol: "calendar", tint: .systemPurple),
                    title: event.title,
                    lines: [.caption(event.date.formatted(.dateTime.year().month(.wide).day()))],
                    value: TimeDisplayFormatter.countdown(to: event.date)
                ))
            },
            backgroundColor: backgroundColor
        )
    }

    private func quickStartTasks(limit: Int) -> [TaskNode] {
        let suggested = store.quickStartTasks(limit: limit)
        let pinnedIDs = store.quickStartTaskIDs
        if let quickStartCache, quickStartCache.pinnedIDs == pinnedIDs {
            let tasks = quickStartCache.taskIDs
                .compactMap { store.task(for: store.latestTaskID(for: $0)) }
                .filter(store.isTaskAvailableForTracking)
            if tasks.count == suggested.count { return tasks }
        }
        quickStartCache = (pinnedIDs, suggested.map(\.id))
        return suggested
    }
}

/// Side column shown next to the diary page on wide iPad and Mac windows.
final class HomeSideListController: ListViewController {
    private let context: SceneContext
    private let builder: HomeSupplementarySectionsBuilder

    var selectedDay = Calendar.current.startOfDay(for: Date()) {
        didSet { reload() }
    }

    var isRecordsExpanded = false {
        didSet { reload() }
    }

    var onToggleRecords: (() -> Void)?

    init(context: SceneContext) {
        self.context = context
        builder = HomeSupplementarySectionsBuilder(context: context)
        super.init()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        builder.resetQuickStartCache()
    }

    override func makeSections() -> [ListSection] {
        let store = context.store
        let snapshot = store.daySnapshot(for: selectedDay, now: max(clock.now, Date()))
        let dayKey = TaskRecurrenceDayKey.value(for: selectedDay, timeZone: Calendar.current.timeZone)
        let hasTaskLines = store.visiblePageLines(forDayKey: dayKey).contains { $0.kind == .task && $0.taskID != nil }
        clock.refresh(
            isLive: !store.activeSegments.isEmpty || snapshot.isLive,
            showsSeconds: snapshot.isLive && snapshot.metrics.wallSeconds < 60
        )
        return builder.sections(
            for: selectedDay,
            snapshot: snapshot,
            hasTaskLines: hasTaskLines,
            quickStartLimit: 6,
            isRecordsExpanded: isRecordsExpanded,
            presenter: self
        ) { [weak self] in
            self?.onToggleRecords?()
        }
    }
}
