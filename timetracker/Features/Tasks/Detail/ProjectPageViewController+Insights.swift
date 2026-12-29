import SnapKit
import UIKit

// MARK: - Quantity

extension ProjectPageViewController {
    /// One-tap row to record quantity progress directly without expanding Time & Records.
    func directQuantityRecordSection(for task: TaskNode) -> ListSection? {
        let actionTask = store.rowActionTarget(for: task).actionTask
        let target: (taskID: UUID, progress: TaskQuantityProgressSnapshot)? = {
            if case let .available(progress) = store.taskQuantityProgressReadState(for: task.id),
               progress.isRecordingAllowed
            {
                return (task.id, progress)
            }
            if actionTask.id != task.id,
               case let .available(progress) = store.taskQuantityProgressReadState(for: actionTask.id),
               progress.isRecordingAllowed
            {
                return (actionTask.id, progress)
            }
            return nil
        }()
        guard let target else { return nil }
        let progress = target.progress
        let progressText = "\(progress.totalAmount.formatted()) / \(progress.targetAmount.formatted()) \(progress.unitLabel)"
        var row = ListRow(
            id: "quantity.quickRecord.row",
            content: [progressText, target.taskID.uuidString],
            configuration: { state in
                var config = UIListContentConfiguration.valueCell()
                config.text = AppStrings.localized("task.quantity.detail.record")
                config.secondaryText = progressText
                config.showIcon("plus.circle.fill", tint: .tintColor, for: state)
                config.textProperties.color = .tintColor
                config.secondaryTextProperties.color = .secondaryLabel
                config.secondaryTextProperties.font = Theme.font(.subheadline, monospacedDigits: true)
                return config.updated(for: state)
            },
            identifier: "project.quantity.quickRecord",
            onSelect: { [weak self] in
                self?.editQuantity(for: target.taskID)
            }
        )
        row.isReorderable = false
        return ListSection(id: "quantity.quickRecord", rows: [row])
    }

    /// At the bottom of the screen the rows that a tap opens would stay out of sight.
    private func showRows(below rowID: String, isExpanded: Bool) {
        reload()
        guard isExpanded else { return }
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        scrollToRow(rowID, at: .top)
    }

    /// Collapsed-by-default "Time & Records" toggle row showing live cumulative duration.
    func timeAndRecordsToggleSection(workedSeconds: Int, isLive: Bool) -> ListSection {
        let title = AppStrings.localized("project.timeAndRecords.title")
        let durationText = DurationFormatter.compact(workedSeconds)
        var row = ListRow(
            id: "project.timeAndRecords.toggle",
            content: [title, durationText, isTimeAndRecordsExpanded.description, isLive.description],
            configuration: { state in
                var config = UIListContentConfiguration.valueCell()
                config.text = title
                config.secondaryText = durationText
                config.showIcon("clock", tint: isLive ? .systemRed : .secondaryLabel, for: state)
                config.secondaryTextProperties.color = isLive ? .systemRed : .secondaryLabel
                config.secondaryTextProperties.font = Theme.font(
                    .subheadline,
                    weight: isLive ? .semibold : .regular,
                    monospacedDigits: true
                )
                return config.updated(for: state)
            },
            identifier: "project.timeAndRecords.toggle",
            isExpanded: isTimeAndRecordsExpanded,
            onSelect: { [weak self] in
                guard let self else { return }
                isTimeAndRecordsExpanded.toggle()
                showRows(below: "project.timeAndRecords.toggle", isExpanded: isTimeAndRecordsExpanded)
            }
        )
        row.isReorderable = false
        row.accessibilityHint = AppStrings.localized(isTimeAndRecordsExpanded ? "tasks.collapse" : "tasks.expand")
        return ListSection(id: "project.timeAndRecords", rows: [row])
    }

    /// Collapsed-by-default "Past Occurrences" section for repeating tasks.
    func pastOccurrencesSection(for task: TaskNode) -> ListSection? {
        let occurrences = store.taskRecurrenceOccurrences
            .filter { $0.templateTaskID == task.id && isPast($0) }
            .sorted { lhs, rhs in
                if lhs.occurrenceDayKey != rhs.occurrenceDayKey {
                    return lhs.occurrenceDayKey > rhs.occurrenceDayKey
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }
        guard store.isTaskRecurrenceTemplate(task) || occurrences.isEmpty == false else {
            return nil
        }

        let title = AppStrings.localized("project.occurrences.title")
        let countText = "\(occurrences.count)"
        var toggleRow = ListRow(
            id: "project.occurrences.toggle",
            content: [title, countText, isPastOccurrencesExpanded.description],
            configuration: { state in
                var config = UIListContentConfiguration.valueCell()
                config.text = title
                config.secondaryText = countText
                config.showIcon("repeat", tint: .secondaryLabel, for: state)
                config.secondaryTextProperties.color = .secondaryLabel
                config.secondaryTextProperties.font = Theme.font(.subheadline, monospacedDigits: true)
                return config.updated(for: state)
            },
            identifier: "project.occurrences.toggle",
            isExpanded: isPastOccurrencesExpanded,
            onSelect: { [weak self] in
                guard let self else { return }
                isPastOccurrencesExpanded.toggle()
                showRows(below: "project.occurrences.toggle", isExpanded: isPastOccurrencesExpanded)
            }
        )
        toggleRow.isReorderable = false
        toggleRow.accessibilityHint = AppStrings.localized(isPastOccurrencesExpanded ? "tasks.collapse" : "tasks.expand")

        guard isPastOccurrencesExpanded else {
            return ListSection(id: "project.occurrences", rows: [toggleRow])
        }

        var rows = [toggleRow]
        if occurrences.isEmpty {
            var empty = ListRow.text(
                id: "project.occurrences.empty",
                title: AppStrings.localized("project.occurrences.empty"),
                titleColor: .secondaryLabel
            )
            empty.isReorderable = false
            rows.append(empty)
        } else {
            rows += occurrences.map(pastOccurrenceRow)
        }
        return ListSection(id: "project.occurrences", rows: rows)
    }

    /// The one of today is still to do, until it is done or skipped.
    private func isPast(_ occurrence: TaskRecurrenceOccurrence) -> Bool {
        let timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? .current
        return occurrence.occurrenceDayKey < TaskRecurrenceDayKey.value(for: Date(), timeZone: timeZone)
            || occurrence.skippedAt != nil
            || store.task(for: occurrence.generatedTaskID)?.isCompleted == true
    }

    /// The day of a repeating task, for the page of that day.
    func occurrenceText(for task: TaskNode) -> String? {
        guard let occurrence = store.taskRecurrenceOccurrences.first(where: { $0.generatedTaskID == task.id })
        else { return nil }
        let date = Self.dateText(occurrence)
        guard occurrence.skippedAt != nil else { return date }
        return [date, AppStrings.localized("project.occurrences.status.skipped")].joined(separator: " · ")
    }

    private static func dateText(_ occurrence: TaskRecurrenceOccurrence) -> String {
        TaskRecurrenceOccurrenceSnapshot(occurrence: occurrence).formattedDateText(locale: AppStrings.resolvedLocale)
    }

    private func pastOccurrenceRow(_ occurrence: TaskRecurrenceOccurrence) -> ListRow {
        let generated = store.task(for: occurrence.generatedTaskID)
        let isOpenable = store.isTaskDetailRouteValid(occurrence.generatedTaskID)
        let dateText = Self.dateText(occurrence)

        let statusText: String
        let symbol: String
        let tint: UIColor
        if let completedAt = generated?.completedAt {
            statusText = Self.completedTimestampText(completedAt)
            symbol = "checkmark.circle.fill"
            tint = .systemGreen
        } else if occurrence.skippedAt != nil {
            statusText = AppStrings.localized("project.occurrences.status.skipped")
            symbol = "forward.end.circle"
            tint = .secondaryLabel
        } else if generated?.isArchivedForLifecycle == true {
            statusText = AppStrings.localized("project.occurrences.status.archived")
            symbol = "archivebox"
            tint = .secondaryLabel
        } else {
            statusText = AppStrings.localized("project.occurrences.status.notDone")
            symbol = "circle"
            tint = .tertiaryLabel
        }

        var row = ListRow(
            id: "project.occurrence.\(occurrence.id.uuidString)",
            content: [dateText, statusText, symbol, isOpenable.description],
            configuration: { state in
                var config = UIListContentConfiguration.subtitleCell()
                config.text = dateText
                config.secondaryText = statusText
                config.showIcon(symbol, tint: tint, for: state)
                config.textProperties.color = isOpenable ? .label : .secondaryLabel
                config.secondaryTextProperties.color = .secondaryLabel
                return config.updated(for: state)
            },
            identifier: "project.occurrence.\(occurrence.generatedTaskID.uuidString)",
            onSelect: isOpenable ? { [weak self] in
                self?.openSubtask(occurrence.generatedTaskID)
            } : nil
        )
        if isOpenable {
            row.accessories = [.disclosureIndicator()]
        }
        row.isReorderable = false

        row.menu = generated.flatMap(skipAction).map { [$0] } ?? []
        return row
    }

    var quantitySections: [ListSection] {
        let title = AppStrings.localized("task.quantity.detail.section")
        switch store.taskQuantityDetail(for: taskID) {
        case .none:
            return []
        case .incomplete:
            return [ListSection(id: "quantity.summary", header: title, rows: [.message(
                id: "quantity.summary.error",
                text: TaskProgressDraftMutationError.incompleteQuantityGraph.localizedDescription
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
            )
        )]
        switch detail.recurrenceRole {
        case .ordinary:
            break
        case .template:
            rows.append(.text(
                id: "quantity.template",
                title: AppStrings.localized("task.quantity.detail.template"),
                symbol: "calendar.badge.clock",
                titleColor: .secondaryLabel
            ))
        case let .generated(occurrence):
            rows.append(.text(
                id: "quantity.occurrence",
                title: AppStrings.localized("task.quantity.detail.occurrence"),
                value: occurrence.formattedDateText()
            ))
        }
        if progress.isRecordingAllowed {
            rows.append(.button(
                id: "quantity.record",
                title: AppStrings.localized("task.quantity.detail.record"),
                symbol: "plus.circle.fill"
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
            onSelect: progress.isRecordingAllowed ? { [weak self] in self?.editQuantity(entry: entry) } : nil
        )
    }

    /// Opens the editor on the goal as it is once pending edits are saved.
    func editQuantity(for targetTaskID: UUID? = nil, entry: TaskQuantityEntrySnapshot? = nil) {
        view.endEditing(true)
        _ = saveNow()
        let targetID = targetTaskID ?? taskID
        guard case let .available(detail) = store.taskQuantityDetail(for: targetID) else { return }
        context.presentationRouter.present(.quantityEntryEditor(progress: detail.progress, entry: entry))
    }
}

// MARK: - Forecast and tracked time

extension ProjectPageViewController {
    var forecastSection: ListSection? {
        let item = store.forecastDisplayItem(for: taskID)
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
        // The time worked stands in the row that opened these.
        if item == nil {
            rows.append(.text(id: "forecast.reason", title: rollup.reason, titleColor: .secondaryLabel))
        } else {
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
                info: .forecast,
                presenter: self
            ),
            footer: store.task(for: taskID).map(store.isForecastOnLatestOccurrence) == true
                ? AppStrings.localized("forecast.reason.recurringTask")
                : item == nil ? nil : [rollup.reason, rollup.historicalPaceDisplayText]
                .compactMap(\.self).joined(separator: "\n"),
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
        // The same number twice says nothing new.
        var rows = [rangeRow]
        if snapshot.totals.grossSeconds != snapshot.totals.wallSeconds {
            rows.append(timeRow(
                "summary.gross", AppStrings.grossTime, snapshot.totals.grossSeconds,
                symbol: "square.stack.3d.up", tint: Theme.grossTime
            ))
        }
        rows.append(timeRow(
            "summary.wall", AppStrings.wallTime, snapshot.totals.wallSeconds,
            symbol: "clock", tint: Theme.wallTime
        ))
        if snapshot.directSeconds > 0, snapshot.descendantSeconds > 0 {
            rows += [
                timeRow(
                    "summary.direct", AppStrings.localized("task.detail.direct"), snapshot.directSeconds,
                    symbol: "smallcircle.filled.circle", tint: Theme.directTime
                ),
                timeRow(
                    "summary.children", AppStrings.localized("task.detail.children"), snapshot.descendantSeconds,
                    symbol: "point.3.connected.trianglepath.dotted", tint: Theme.subtaskTime
                ),
            ]
        }
        return ListSection(id: "summary", header: AppStrings.localized("analytics.summary.title"), rows: rows)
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
            )
        )
    }

    private func analysisSection(_ snapshot: TaskAnalyticsSnapshot) -> ListSection {
        var rows: [ListRow] = []
        let total = snapshot.totals.grossSeconds
        if total == 0 {
            rows.append(.empty(id: "analysis.empty", key: "task.detail.emptyRange", symbol: "chart.bar"))
        } else {
            let direct = snapshot.directSeconds, children = snapshot.descendantSeconds
            if children > 0 {
                rows.append(ListRow(id: "analysis.contribution", content: [direct, children], configuration: { _ in
                    ViewConfiguration<TaskContributionView>(make: { TaskContributionView() }) {
                        $0.configure(direct: direct, children: children)
                    }
                }))
            }
            // Not again what the summary above already says.
            let shown = [total, snapshot.totals.wallSeconds, direct, children]
            let average = snapshot.rhythm.averageSegmentSeconds, longest = snapshot.rhythm.longestContinuousSeconds
            if average != longest, shown.contains(average) == false {
                rows.append(timeRow(
                    "analysis.average", AppStrings.localized("analytics.rhythm.averageSegment"),
                    average, symbol: "timer", tint: .systemBlue
                ))
            }
            if shown.contains(longest) == false {
                rows.append(timeRow(
                    "analysis.longest", AppStrings.localized("analytics.rhythm.longest"),
                    longest, symbol: "arrow.left.and.right", tint: .systemIndigo
                ))
            }
            rows.append(.detail(
                id: "analysis.switches",
                DetailRow(
                    icon: .init(symbol: "arrow.triangle.swap", tint: .systemOrange),
                    title: AppStrings.localized("analytics.quality.switches"),
                    value: "\(snapshot.quality.switchCount)",
                    amount: snapshot.quality.switchCount
                )
            ))
            rows += (snapshot.childBreakdown.count > 1 ? snapshot.childBreakdown : []).map { item in
                .detail(id: "analysis.child.\(item.id)", DetailRow(
                    icon: .init(symbol: item.iconName, tint: UIColor.task(hex: item.colorHex) ?? .systemBlue),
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
        let onChange: (AnalyticsRange) -> Void = { [weak self] in
            self?.range = $0
            self?.reload()
        }
        // Three words side by side do not fit the largest sizes.
        return traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? .picker(
                id: "range.menu", title: title, options: options, selection: range, onChange: onChange
            )
            : .segments(
                id: "range", title: title, options: options, selection: range, onChange: onChange
            )
    }

    private func recordsSection(_ records: [TimeSegment]) -> ListSection {
        let empty = ListRow.empty(id: "history.empty", key: "task.records.empty", symbol: "clock")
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
                title: "\(TimeDisplayFormatter.monthDayHourMinute(record.startedAt)) – \(end)",
                lines: task.map { [.caption(store.path(for: $0))] } ?? [],
                value: DurationFormatter.compact(seconds),
                amount: seconds
            ),
            hint: AppStrings.localized("timeline.editSegment")
        ) { [context] in
            context.presentationRouter.presentEditSegment(record.id, using: context.store)
        }
        return row.recordMenu(for: record.id, taskID: record.taskID, context: context, presenter: self)
    }
}

/// How much of a task's time was its own and how much its subtasks'.
private final class TaskContributionView: UIStackView {
    private static let series = [(id: "direct", color: Theme.directTime), (id: "children", color: Theme.subtaskTime)]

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
