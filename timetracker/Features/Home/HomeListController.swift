import UIKit

/// The sections of Today, or the half of them shown in one of two columns.
final class HomeListController: ListViewController {
    enum Sections {
        case all
        case main
        case side
    }

    var sections = Sections.all {
        didSet {
            quickStart = nil
            reload()
        }
    }

    private let context: SceneContext
    private var heatmaps = ActivityHeatmapCache()
    /// The tasks of Quick Start and the pins they go with. They stay as long as
    /// the page does, so that no row moves away under the pointer.
    private var quickStart: (pinnedIDs: [UUID], taskIDs: [UUID])?

    private var store: TimeTrackerStore {
        context.store
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        quickStart = nil
    }

    override func makeSections() -> [ListSection] {
        // The clock stands still while nothing runs, which a timer just started ends.
        let today = store.todaySnapshot(now: max(clock.now, Date()), quickStartLimit: sections == .all ? 4 : 6)
        clock.refresh(isLive: today.live.isLive || store.activePomodoroRun != nil)
        let content = today.content
        let quickStart = quickStartSection(quickStartTasks(from: content.quickStartTasks))
        let plans = [forecasts(store.forecastDisplayItems(limit: 3)), countdowns(content.countdownEvents)].compactMap(\.self)
        if sections == .side { return [quickStart] + plans }

        let current = [now(content.activeSegments), overview(today.live.metrics), week()]
            + ListSection.heatmaps(heatmaps.snapshots(from: store, now: clock.now), presenter: self)
        let timeline = timeline(today.live)
        return sections == .main ? current + [timeline] : current + [quickStart, timeline] + plans
    }

    private func openTask(_ taskID: UUID) {
        store.openTaskDetail(taskID, in: .today)
    }

    // MARK: - Timers

    private func now(_ segments: [TimeSegment]) -> ListSection {
        let timers = segments.map { segment in
            ListRow.task(
                TaskRowContent(
                    identity: identity(of: segment),
                    note: store.focusRun(of: segment).map {
                        .init(symbol: "flame.fill", text: store.pomodoroProgressText(for: $0))
                    },
                    timer: .init(kind: .stop, identifier: "home.timer.stop.\(segment.id.uuidString)"),
                    runningSince: segment.startedAt,
                    summaryIdentifier: "home.activeTimer.task.\(segment.taskID.uuidString)",
                    accessibilityValue: AppStrings.localized("status.running"),
                    accessibilityHint: AppStrings.localized("tasks.openDetail")
                ),
                id: "active.\(segment.id)",
                identifier: "home.activeTimer.\(segment.id.uuidString)",
                actions: store.task(for: segment.taskID).map { TaskActions(task: $0, context: context) },
                onTimer: { [context] in context.stop(segment) },
                onSelect: { [weak self] in self?.openTask(segment.taskID) }
            )
        }
        return ListSection(
            id: "now",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("home.now.title"), identifier: "home.activeTimers"
            ),
            footer: segments.isEmpty ? AppStrings.localized("timer.chooseTaskFooter") : nil,
            rows: timers + [breakRow()].compactMap(\.self) + [startRow(id: "start", identifier: "home.startTimer")]
        )
    }

    /// No timer runs during the break of a Pomodoro.
    private func breakRow() -> ListRow? {
        guard let run = store.activePomodoroRun, run.state == .shortBreak || run.state == .longBreak,
              let deadline = run.phaseDeadline else { return nil }
        return .detail(
            id: "break",
            DetailRow(
                icon: .init(symbol: "cup.and.saucer.fill", tint: Theme.breakTime),
                title: store.pomodoroStateLabel(for: run),
                lines: [.caption(store.taskTitle(for: run))],
                value: deadline > clock.now
                    ? String(
                        format: AppStrings.localized("home.break.untilFormat"),
                        TimeDisplayFormatter.hourMinute(deadline)
                    )
                    : AppStrings.localized("pomodoro.breakEnded")
            ),
            identifier: "home.break"
        ) { [store] in store.showDestination(.pomodoro) }
    }

    private func startRow(id: String, identifier: String) -> ListRow {
        let mode = store.timerPickerMode
        return .button(
            id: id, title: mode.title, symbol: mode.systemImage, identifier: identifier
        ) { [context] in context.presentationRouter.present(.startTaskPicker) }
    }

    /// A running segment outlives its task's row until the task syncs.
    private func identity(of segment: TimeSegment) -> TaskIdentityPresentation {
        if let task = store.task(for: segment.taskID) { return store.taskIdentityPresentation(for: task) }
        let title = store.displayTitle(for: segment)
        let path = store.displayPath(for: segment)
        return TaskIdentityPresentation(
            id: segment.taskID,
            title: title,
            parentPath: path,
            fullPath: path.isEmpty ? title : "\(path) / \(title)",
            visual: TaskVisualPresentation(iconName: nil, colorHex: nil)
        )
    }

    private func quickStartTasks(from suggested: [TaskNode]) -> [TaskNode] {
        let pinnedIDs = store.quickStartTaskIDs
        if let quickStart, quickStart.pinnedIDs == pinnedIDs {
            let tasks = quickStart.taskIDs.compactMap { store.task(for: store.latestTaskID(for: $0)) }
                .filter(store.isTaskAvailableForTracking)
            if tasks.count == suggested.count { return tasks }
        }
        quickStart = (pinnedIDs, suggested.map(\.id))
        return suggested
    }

    /// It only starts timers. One that runs is stopped above, under Now.
    private func quickStartSection(_ tasks: [TaskNode]) -> ListSection {
        let rows = tasks.map { task in
            let isRunning = store.activeSegment(for: task.id) != nil
            return ListRow.task(
                TaskRowContent(
                    identity: store.taskIdentityPresentation(for: task),
                    timer: .init(
                        kind: isRunning ? .running : store.timerActionKind(for: task),
                        identifier: "home.quickStart.timer.\(task.id.uuidString)",
                        isEnabled: isRunning == false
                    ),
                    summaryIdentifier: "home.quickStart.task.\(task.id.uuidString)",
                    accessibilityValue: isRunning ? AppStrings.localized("status.running") : nil,
                    accessibilityHint: AppStrings.localized("tasks.openDetail")
                ),
                id: "quickStart.\(task.id)",
                actions: TaskActions(task: task, context: context),
                onTimer: { [context] in context.toggleTimer(for: task) },
                onSelect: { [weak self] in self?.openTask(task.id) }
            )
        }
        let edit = ListRow.button(
            id: "quickStart.edit",
            title: AppStrings.localized("quickStart.edit"),
            symbol: "slider.horizontal.3",
            identifier: "home.quickStart.edit"
        ) { [context] in
            context.presentationRouter.present(
                .quickStartEditor(selectedIDs: context.store.quickStartTaskIDs)
            )
        }
        return ListSection(
            id: "quickStart",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.quickStart, identifier: "home.quickStart", info: .quickStart, presenter: self
            ),
            footer: tasks.isEmpty ? AppStrings.localized("quickStart.empty.description") : nil,
            rows: (rows.isEmpty
                ? [startRow(id: "quickStart.start", identifier: "home.quickStart.startTimer")]
                : rows) + [edit]
        )
    }

    // MARK: - Time

    private func overview(_ metrics: TrackedTimeTotals) -> ListSection {
        let showsWall = store.preferences.showGrossAndWallTogether
        var rows = [ListRow.detail(id: "overview.gross", DetailRow(
            icon: .init(symbol: "square.stack.3d.up", tint: Theme.grossTime),
            title: AppStrings.grossTime,
            value: DurationFormatter.compact(metrics.grossSeconds),
            amount: metrics.grossSeconds,
            isValueProminent: true
        ), identifier: "home.overview.gross")]
        if showsWall {
            rows.append(.detail(id: "overview.wall", DetailRow(
                icon: .init(symbol: "clock", tint: Theme.wallTime),
                title: AppStrings.wallTime,
                value: DurationFormatter.compact(metrics.wallSeconds),
                amount: metrics.wallSeconds,
                isValueProminent: true
            ), identifier: "home.overview.wall"))
        }
        return ListSection(
            id: "overview",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("home.overview.title"),
                identifier: "home.overview.header",
                info: .overview(showsWallTime: showsWall),
                presenter: self
            ),
            rows: rows
        )
    }

    private func week() -> ListSection {
        let week = store.weeklyGrossTimeSnapshot(now: clock.now)
        let showsWall = store.preferences.showGrossAndWallTogether
        func totals(_ key: String, _ format: (Int) -> String) -> String {
            guard showsWall else { return format(week.totalGrossSeconds) }
            return String.localizedStringWithFormat(
                AppStrings.localized(key), format(week.totalGrossSeconds), format(week.totalWallSeconds)
            )
        }
        let title = AppStrings.localized("home.weeklyGross.title")
        let row = week.hasTrackedTime
            ? ListRow(id: "week", configuration: { _ in
                ViewConfiguration<DailyTimeSeriesChartView>(make: { DailyTimeSeriesChartView() }) { chart in
                    chart.configure(
                        points: week.daily,
                        mode: showsWall ? .grossAndWallBars : .grossBars,
                        height: 180,
                        accessibilityTitle: title,
                        accessibilitySummary: totals("home.weeklyGross.accessibilitySummaryFormat") {
                            DurationFormatter.spoken($0)
                        }
                    )
                }
            }, identifier: "home.weeklyGross.chart")
            : .text(
                id: "week.empty",
                title: AppStrings.localized("home.weeklyGross.empty"),
                subtitle: AppStrings.localized("home.weeklyGross.emptyDescription"),
                symbol: "chart.bar.xaxis",
                identifier: "home.weeklyGross.empty"
            )
        return ListSection(
            id: "week",
            headerConfiguration: SectionHeaderView.configuration(
                title: title,
                subtitle: week.hasTrackedTime ? totals("home.weeklyGross.totalFormat") { DurationFormatter.chart($0) } : nil,
                identifier: "home.weeklyGross.header",
                info: showsWall ? .weeklyGross : nil,
                presenter: self
            ),
            rows: [row]
        )
    }

    private func timeline(_ live: TodayLiveSnapshot) -> ListSection {
        var rows = live.rows.compactMap { entry -> ListRow? in
            guard let segment = live.segmentByID[entry.id] else { return nil }
            return .segmentRecord(
                id: "record.\(entry.id.uuidString)",
                segment: segment,
                entry: entry,
                context: context,
                presenter: self
            ) { [weak self] in self?.openTask($0) }
        }
        if live.rows.isEmpty {
            rows = [.text(
                id: "timeline.empty",
                title: AppStrings.noTodaySegments,
                subtitle: AppStrings.localized("empty.noTodaySegments.description"),
                symbol: "clock",
                titleColor: .secondaryLabel
            )]
        } else {
            rows.insert(ListRow(id: "timeline.chart", configuration: { [context] _ in
                ViewConfiguration<TimelineChartView> { chart in
                    chart.configure(live.timeline) {
                        context.presentationRouter.presentEditSegment($0, using: context.store)
                    }
                    chart.accessibilityIdentifier = "home.timeline.chart"
                }
            }), at: 0)
        }
        return ListSection(
            id: "timeline",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.todayTimeline, identifier: "home.timeline"
            ),
            rows: rows
        )
    }

    // MARK: - Plans

    private func forecasts(_ forecasts: [ForecastDisplayItem]) -> ListSection? {
        let rows = forecasts.compactMap { item in
            store.task(for: item.taskID).map { forecastRow($0, rollup: item.rollup) }
        }
        guard rows.isEmpty == false else { return nil }
        return ListSection(
            id: "forecasts",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("forecast.today.title"),
                identifier: "home.forecasts.header",
                info: .forecast,
                presenter: self
            ),
            rows: rows
        )
    }

    private func forecastRow(_ task: TaskNode, rollup: TaskRollup) -> ListRow {
        let visual = store.taskIdentityPresentation(for: task).visual
        let tint = UIColor.task(hex: visual.colorHex) ?? .systemBlue
        let days = rollup.projectedDays == nil ? rollup.confidence.displayName : rollup.projectedDaysDisplayText
        let pace = rollup.historicalPaceDisplayText
        let progress = rollup.checklistProgress.totalCount > 0 ? rollup.checklistProgress.label : nil
        return .detail(
            id: "forecast.\(task.id)",
            DetailRow(
                icon: .init(symbol: visual.symbolName, tint: tint),
                title: task.title,
                lines: [
                    store.parentPath(for: task).map { .caption($0) },
                    .strong([
                        rollup.remainingDisplayText, rollup.projectedDays == nil ? nil : days,
                    ].compactMap(\.self).joined(separator: " · ")),
                    .caption(rollup.reason),
                    pace.map { .caption($0) },
                ].compactMap(\.self),
                progress: .init(fraction: rollup.completionFraction, tint: tint),
                value: progress,
                spoken: .init(label: task.title, value: ListFormatter.localizedString(byJoining: [
                    String.localizedStringWithFormat(
                        AppStrings.localized("forecast.accessibilityValueFormat"),
                        rollup.remainingDisplayText, days, rollup.reason
                    ),
                    pace,
                    progress,
                ].compactMap(\.self)))
            ),
            hint: AppStrings.localized("tasks.openDetail")
        ) { [weak self] in self?.openTask(task.id) }
    }

    private func countdowns(_ events: [CountdownEvent]) -> ListSection? {
        guard events.isEmpty == false else { return nil }
        return ListSection(
            id: "countdown",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("settings.countdown"), identifier: "home.countdown"
            ),
            rows: events.map { event in
                .detail(id: "countdown.\(event.id)", DetailRow(
                    icon: .init(symbol: "calendar", tint: .systemPurple),
                    title: event.title,
                    lines: [.caption(event.date.formatted(.dateTime.year().month(.wide).day()))],
                    value: TimeDisplayFormatter.countdown(to: event.date)
                ))
            }
        )
    }
}
