import SnapKit
import UIKit

// MARK: - Quantity

extension TaskDetailViewController {
    var quantitySections: [ListSection] {
        let title = AppStrings.localized("task.quantity.detail.section")
        switch store.taskQuantityDetail(for: taskID) {
        case .none:
            return []
        case .incomplete:
            return [ListSection(id: "quantity.summary", header: title, rows: [.message(
                id: "quantity.summary.error",
                text: TaskProgressDraftMutationError.incompleteQuantityGraph.localizedDescription,
                identifier: "task.detail.quantity.sync.error"
            )])]
        case let .available(detail):
            let summary = ListSection(id: "quantity.summary", header: title, rows: summaryRows(detail))
            guard detail.entries.isEmpty == false else { return [summary] }
            return [summary, ListSection(
                id: "quantity.history",
                header: AppStrings.localized("task.quantity.detail.history"),
                rows: detail.entries.map { entryRow($0, progress: detail.progress) }
            )]
        }
    }

    private func summaryRows(_ detail: TaskQuantityDetailSnapshot) -> [ListRow] {
        let progress = detail.progress
        func labeled(_ key: String, _ amount: Int64) -> String {
            "\(AppStrings.localized(key)) \(amount.formatted()) \(progress.unitLabel)"
        }
        var rows = [ListRow.detail(
            id: "quantity.progress",
            DetailRow(
                title: AppStrings.localized("editor.checklist.completed"),
                lines: [.caption(labeled("task.quantity.detail.remaining", progress.remainingAmount))],
                progress: .init(fraction: progress.fractionCompleted, tint: .tintColor),
                value: "\(progress.totalAmount.formatted()) \(progress.unitLabel)",
                amount: Int(progress.totalAmount),
                isValueProminent: true,
                valueCaption: labeled("task.quantity.editor.target", progress.targetAmount),
                spoken: .init(
                    label: AppStrings.localized("task.quantity.detail.progress"),
                    value: String.localizedStringWithFormat(
                        AppStrings.localized("task.quantity.detail.progressFormat"),
                        progress.totalAmount, progress.targetAmount, progress.unitLabel
                    )
                )
            ),
            identifier: "task.detail.quantity.progress"
        )]
        switch detail.recurrenceRole {
        case .ordinary:
            break
        case .template:
            rows.append(.text(
                id: "quantity.template",
                title: AppStrings.localized("task.quantity.detail.template"),
                symbol: "calendar.badge.clock",
                titleColor: .secondaryLabel,
                identifier: "task.detail.quantity.template"
            ))
        case let .generated(occurrence):
            rows.append(.text(
                id: "quantity.occurrence",
                title: AppStrings.localized("task.quantity.detail.occurrence"),
                value: occurrence.formattedDateText(),
                identifier: "task.detail.quantity.occurrence"
            ))
        }
        if progress.isRecordingAllowed {
            rows.append(.button(
                id: "quantity.record",
                title: AppStrings.localized("task.quantity.detail.record"),
                symbol: "plus.circle.fill",
                identifier: "task.detail.quantity.record"
            ) { [weak self] in self?.editQuantity() })
        }
        return rows
    }

    private func entryRow(_ entry: TaskQuantityEntrySnapshot, progress: TaskQuantityProgressSnapshot) -> ListRow {
        .detail(
            id: "quantity.entry.\(entry.id.uuidString)",
            DetailRow(
                title: "\(entry.amount.formatted()) \(progress.unitLabel)",
                lines: [.caption(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))]
            ),
            showsDisclosure: progress.isRecordingAllowed,
            identifier: "task.detail.quantity.entry.\(entry.id.uuidString)",
            onSelect: progress.isRecordingAllowed ? { [weak self] in self?.editQuantity(entry) } : nil
        )
    }

    /// Opens the editor on the goal as it is once pending edits are saved.
    private func editQuantity(_ entry: TaskQuantityEntrySnapshot? = nil) {
        view.endEditing(true)
        guard saveNow(), case let .available(detail) = store.taskQuantityDetail(for: taskID) else { return }
        context.presentationRouter.present(.quantityEntryEditor(progress: detail.progress, entry: entry))
    }
}

// MARK: - Forecast and tracked time

extension TaskDetailViewController {
    var forecastSection: ListSection? {
        let isOnTodaysTask = store.task(for: taskID).map(store.isForecastOnTodaysTask) == true
        let item = isOnTodaysTask ? nil : store.forecastDisplayItem(for: taskID)
        guard let rollup = item?.rollup ?? store.rollup(for: taskID) else { return nil }
        func value(_ name: String, _ value: String) -> ListRow {
            .text(id: "forecast.\(name)", title: AppStrings.localized("forecast.\(name)"), value: value)
        }
        var rows: [ListRow] = []
        if let item, item.taskID != taskID, let child = store.task(for: item.taskID) {
            rows.append(.text(
                id: "forecast.child",
                title: String(format: AppStrings.localized("forecast.showingChildFormat"), child.title),
                titleColor: .secondaryLabel
            ))
        }
        rows.append(value("worked", DurationFormatter.compact(rollup.workedSeconds)))
        if item != nil {
            rows += [
                value("remaining", DurationFormatter.compact(rollup.remainingSeconds ?? 0)),
                value("projectedDays", rollup.projectedDaysDisplayText),
                value("confidence", rollup.confidence.displayName),
            ]
        }
        return ListSection(
            id: "forecast",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("forecast.panel.title"),
                identifier: "task.detail.forecast",
                info: .forecast,
                presenter: self
            ),
            footer: isOnTodaysTask
                ? AppStrings.localized("forecast.reason.dailyTask")
                : rollup.reason,
            rows: rows
        )
    }

    func analyticsSections(_ task: TaskNode) -> [ListSection] {
        let request = store.taskAnalyticsSnapshotRequest(
            for: task, range: range, referenceDate: clock.now, liveNow: clock.now
        )
        guard let snapshot = store.taskAnalyticsSnapshot(for: request, now: clock.now) else { return [] }
        return [
            overviewSection(snapshot),
            analysisSection(snapshot),
            recordsSection(store.visibleRecentSegments(forTaskIDs: request.taskIDs)),
        ]
    }

    private func overviewSection(_ snapshot: TaskAnalyticsSnapshot) -> ListSection {
        ListSection(id: "summary", header: AppStrings.localized("analytics.summary.title"), rows: [
            rangeRow,
            timeRow(
                "summary.gross", AppStrings.grossTime, snapshot.totals.grossSeconds,
                symbol: "square.stack.3d.up", tint: Theme.grossTime
            ),
            timeRow(
                "summary.wall", AppStrings.wallTime, snapshot.totals.wallSeconds,
                symbol: "timeline.selection", tint: Theme.wallTime
            ),
            timeRow(
                "summary.direct", AppStrings.localized("task.detail.direct"), snapshot.directSeconds,
                symbol: "smallcircle.filled.circle", tint: .systemIndigo
            ),
            timeRow(
                "summary.children", AppStrings.localized("task.detail.children"), snapshot.descendantSeconds,
                symbol: "point.3.connected.trianglepath.dotted", tint: .systemTeal
            ),
        ])
    }

    private func timeRow(
        _ name: String, _ title: String, _ seconds: Int, symbol: String, tint: UIColor
    ) -> ListRow {
        .detail(
            id: name,
            DetailRow(
                icon: .init(symbol: symbol, tint: tint),
                title: title,
                value: DurationFormatter.compact(seconds),
                amount: seconds
            ),
            identifier: "task.detail.\(name)"
        )
    }

    private func analysisSection(_ snapshot: TaskAnalyticsSnapshot) -> ListSection {
        var rows: [ListRow] = []
        let total = snapshot.totals.grossSeconds
        if total == 0 {
            var empty = ListRow.empty(id: "analysis.empty", key: "task.detail.emptyRange", symbol: "chart.bar")
            empty.identifier = "task.detail.analysis.empty"
            rows.append(empty)
        } else {
            let direct = snapshot.directSeconds, children = snapshot.descendantSeconds
            if children > 0 {
                rows.append(ListRow(id: "analysis.contribution", content: [direct, children], configuration: { _ in
                    ViewConfiguration<TaskContributionView>(make: { TaskContributionView() }) {
                        $0.configure(direct: direct, children: children)
                    }
                }))
            }
            rows += [
                timeRow(
                    "analysis.average", AppStrings.localized("analytics.rhythm.averageSegment"),
                    snapshot.rhythm.averageSegmentSeconds, symbol: "timer", tint: .systemBlue
                ),
                timeRow(
                    "analysis.longest", AppStrings.localized("analytics.rhythm.longest"),
                    snapshot.rhythm.longestContinuousSeconds, symbol: "arrow.left.and.right", tint: .systemIndigo
                ),
                .detail(
                    id: "analysis.switches",
                    DetailRow(
                        icon: .init(symbol: "arrow.triangle.swap", tint: .systemOrange),
                        title: AppStrings.localized("analytics.quality.switches"),
                        value: "\(snapshot.quality.switchCount)",
                        amount: snapshot.quality.switchCount
                    ),
                    identifier: "task.detail.analysis.switches"
                ),
            ]
            rows += (children > 0 ? snapshot.childBreakdown : []).map { item in
                .detail(id: "analysis.child.\(item.id)", DetailRow(
                    icon: .init(symbol: item.iconName, tint: UIColor.task(hex: item.colorHex) ?? .systemBlue, style: .soft),
                    title: item.title,
                    lines: [.caption(item.subtitle)],
                    value: DurationFormatter.compact(item.grossSeconds),
                    amount: item.grossSeconds,
                    valueCaption: AnalyticsDistribution.percentage(item.grossSeconds, of: total)
                ))
            }
        }
        return ListSection(
            id: "analysis",
            header: AppStrings.localized("task.detail.analysis"),
            footer: AppStrings.localized("task.detail.analysisSubtitle"),
            rows: rows
        )
    }

    private var rangeRow: ListRow {
        let title = AppStrings.localized("analytics.range")
        let options = AnalyticsRange.allCases.map { (value: $0, title: $0.displayName) }
        let identifier = "task.detail.analysis.range"
        let onChange: (AnalyticsRange) -> Void = { [weak self] in
            self?.range = $0
            self?.reload()
        }
        // Three words side by side do not fit the largest sizes.
        return traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? .picker(
                id: "range.menu", title: title, options: options, selection: range,
                identifier: identifier, onChange: onChange
            )
            : .segments(
                id: "range", title: title, options: options, selection: range,
                identifier: identifier, onChange: onChange
            )
    }

    private func recordsSection(_ records: [TimeSegment]) -> ListSection {
        var empty = ListRow.empty(id: "history.empty", key: "task.records.empty", symbol: "clock")
        empty.identifier = "task.detail.history.empty"
        return ListSection(
            id: "history",
            header: AppStrings.localized("task.detail.recentSessions"),
            footer: AppStrings.localized("task.detail.recentSubtitle"),
            rows: records.isEmpty ? [empty] : records.map(recordRow)
        )
    }

    private func recordRow(_ record: TimeSegment) -> ListRow {
        let seconds = TrackedTimePolicy.elapsedSeconds(
            startedAt: record.startedAt, endedAt: record.endedAt, now: clock.now
        )
        let task = record.taskID == taskID ? nil : store.task(for: record.taskID)
        let end = record.endedAt.map { TimeDisplayFormatter.hourMinute($0) } ?? AppStrings.localized("common.now")
        let row = ListRow.detail(
            id: "history.\(record.id.uuidString)",
            DetailRow(
                title: "\(TimeDisplayFormatter.monthDayHourMinute(record.startedAt)) - \(end)",
                lines: task.map { [.caption(store.path(for: $0))] } ?? [],
                // Seconds would stand still between two minutes.
                value: record.endedAt == nil ? DurationFormatter.compact(seconds) : DurationFormatter.chart(seconds),
                amount: seconds
            ),
            identifier: "task.detail.history.\(record.id.uuidString)",
            hint: AppStrings.localized("timeline.editSegment")
        ) { [context] in
            context.presentationRouter.presentEditSegment(record.id, using: context.store)
        }
        return row.recordMenu(for: record.id, taskID: record.taskID, context: context, presenter: self)
    }
}

/// How much of a task's time was its own and how much its subtasks'.
private final class TaskContributionView: UIStackView {
    private static let series: [(id: String, color: UIColor)] = [("direct", .systemBlue), ("children", .systemGreen)]

    private let bar = StackedBarView(height: 14)
    private let legend = UIStackView()

    init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .leading
        spacing = 8
        for (id, color) in Self.series {
            legend.addArrangedSubview(
                ChartLegendItemView(color: color, title: AppStrings.localized("task.detail.\(id)"))
            )
        }
        legend.alignment = .leading
        for view in [bar, legend] { addArrangedSubview(view) }
        bar.snp.makeConstraints { $0.width.equalToSuperview() }
        isAccessibilityElement = true
        accessibilityLabel = AppStrings.localized("task.detail.analysis")
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(direct: Int, children: Int) {
        let values = [direct, children]
        bar.configure(zip(Self.series, values).filter { $1 > 0 }.map { series, value in
            .init(id: series.id, color: series.color, value: value)
        })
        let total = direct + children
        accessibilityValue = zip(Self.series, values).map { series, value in
            "\(AppStrings.localized("task.detail.\(series.id)")) \(AnalyticsDistribution.percentage(value, of: total))"
        }.joined(separator: ", ")
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        legend.axis = stacks ? .vertical : .horizontal
        legend.spacing = stacks ? 6 : 16
    }
}
