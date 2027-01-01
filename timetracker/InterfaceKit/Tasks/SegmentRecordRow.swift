import UIKit

extension ListRow {
    /// One ledger record: tap edits the record; the context menu and a swipe
    /// open its task or delete it. `entry` overrides the stored
    /// segment with the visible part of it.
    static func segmentRecord(
        id: String,
        segment: TimeSegment,
        entry: AnalyticsTimelineEntry? = nil,
        showsDate: Bool = false,
        context: SceneContext,
        presenter: UIViewController,
        openTask: @escaping (UUID) -> Void
    ) -> ListRow {
        let store = context.store
        let taskID = segment.taskID
        let hasPage = store.isTaskDetailRouteValid(taskID)
        let display = store.display(for: segment)
        let source: (title: String, tint: UIColor)? = switch segment.source {
        // Adapted to the background, unlike the system's orange and pink.
        case .pomodoro: (AppStrings.pomodoro, .task(hex: "FF2D55") ?? .label)
        case .manual: (AppStrings.localized("source.manual"), .task(hex: "F97316") ?? .label)
        default: nil
        }
        let record = SegmentRecordView.Record(
            id: segment.id,
            visual: display.visual,
            title: display.title,
            source: source?.title,
            sourceTint: source?.tint,
            startedAt: entry?.startedAt ?? segment.startedAt,
            endedAt: entry.map { $0.isRunning ? nil : $0.endedAt } ?? segment.endedAt,
            startedEarlier: entry.flatMap { segment.startedAt < $0.startedAt ? segment.startedAt : nil },
            showsDate: showsDate
        )
        // Left alone while nothing it shows changes, so an open menu stays open.
        let row = ListRow(
            id: id,
            content: [record, record.timeRange, taskID, hasPage] as [AnyHashable],
            configuration: { _ in
                ViewConfiguration<SegmentRecordView>(minimumHeight: Theme.minimumTarget) { view in
                    view.configure(record)
                }
            },
            accessibilityHint: AppStrings.localized("timeline.editSegment"),
            onSelect: {
                context.presentationRouter.presentEditSegment(segment.id, using: store)
            }
        )
        return row.recordMenu(
            for: segment,
            on: record.startedAt,
            context: context,
            presenter: presenter,
            openTask: hasPage ? { openTask(taskID) } : nil
        )
    }

    /// What every ledger record offers, from a context menu and a swipe:
    /// edit, choose a task for time without one, open task (when applicable) or delete.
    func recordMenu(
        for segment: TimeSegment,
        on day: Date,
        context: SceneContext,
        presenter: UIViewController,
        openTask: (() -> Void)? = nil
    ) -> ListRow {
        var row = self
        row.menu = Self.recordActions(
            segment,
            on: day,
            context: context,
            presenter: presenter,
            openTask: openTask
        )
        row.trailingSwipe = row.menu.filter { $0.isDestructive || $0.swipeTitle != nil }.reversed()
        row.menuTitle = context.store.recordName(SegmentEditorDraftBaseline(segment: segment))
        return row
    }

    private static func recordActions(
        _ segment: TimeSegment,
        on day: Date,
        context: SceneContext,
        presenter: UIViewController,
        openTask: (() -> Void)?
    ) -> [RowAction] {
        let store = context.store
        let segmentID = segment.id, taskID = segment.taskID
        var actions: [RowAction] = []
        if taskID == TimeSession.unassignedTaskID {
            actions.append(RowAction(title: AppStrings.localized("segment.classify.title"), symbol: "tag") {
                context.presentClassification(of: segment)
            })
        }
        actions.append(
            RowAction(title: AppStrings.localized("timeline.editSegment"), symbol: "pencil") {
                context.presentationRouter.presentEditSegment(segmentID, using: store)
            }
        )
        if let openTask {
            actions.append(
                RowAction(
                    title: AppStrings.localized("page.menu.openTask"), swipeTitle: AppStrings.localized("page.chip.open"),
                    symbol: "arrow.up.forward.square"
                ) {
                    openTask()
                }
            )
        }
        actions += [
            RowAction(
                title: AppStrings.localized("timeline.deleteSegment"),
                swipeTitle: AppStrings.delete,
                symbol: "trash",
                isDestructive: true
            ) { [weak presenter] in
                guard let baseline = store.segmentEditorDraft(for: segmentID)?.baseline else {
                    context.feedbackRouter.present(SegmentMutationError.inconsistentSession)
                    return
                }
                let taskTitle = store.ledgerDomainStore.segment(for: segmentID).map(store.displayTitle(for:))
                    ?? store.taskDisplay(for: taskID).title
                presenter?.confirmDeletion(of: baseline, in: store) {
                    let name = String(format: AppStrings.localized("undo.record.deletedFormat"), taskTitle)
                    let toastMessage = String(format: AppStrings.localized("undo.record.deletedToastFormat"), taskTitle)
                    context.performRecordChange(name: name, about: day, toastMessage: toastMessage) {
                        try $0.deleteSegment(segmentID, expectedBaseline: baseline)
                    }
                }
            },
        ]
        return actions
    }
}

extension ListRow {
    /// At the end of a list of records.
    static func addTime(taskID: UUID? = nil, on day: Date? = nil, context: SceneContext) -> ListRow {
        .button(id: "record.add", title: AppStrings.addTime, symbol: "calendar.badge.plus") {
            context.presentationRouter.presentManualTime(taskID: taskID, on: day, using: context.store)
        }
    }
}

/// Task name (with non-timer source) above the time range and duration.
final class SegmentRecordView: UIStackView {
    struct Record: Hashable {
        let id: UUID
        let visual: TaskVisualPresentation
        let title: String
        /// Nil for ordinary timed segments; shown only for Focus or Manual records.
        let source: String?
        let sourceTint: UIColor?
        let startedAt: Date
        /// Nil while running.
        let endedAt: Date?
        /// Where a record that reaches in from an earlier day really began.
        var startedEarlier: Date?
        let showsDate: Bool

        var timeRange: String {
            let isOpen = endedAt.map { $0 > Date() } ?? true
            let end = isOpen
                ? AppStrings.localized("common.now")
                : TimeDisplayFormatter.hourMinute(endedAt ?? startedAt)
            let start = if let startedEarlier {
                TaskAttributeFormatter.shortDayLabel(for: startedEarlier, now: startedAt, namesWeekdays: false)
                    + " " + TimeDisplayFormatter.hourMinute(startedEarlier)
            } else if showsDate {
                TimeDisplayFormatter.monthDayHourMinute(startedAt)
            } else {
                TimeDisplayFormatter.hourMinute(startedAt)
            }
            return "\(start) – \(end)"
        }
    }

    private let icon = IconView()
    private let titleLabel = UILabel()
    private let sourceLabel = UILabel()
    private let rangeLabel = UILabel()
    private let durationLabel = ElapsedTimeLabel()
    private let topLine = UIStackView()
    private let bottomLine = UIStackView()

    init() {
        super.init(frame: .zero)
        isAccessibilityElement = true
        titleLabel.font = Theme.font(.subheadline, weight: .semibold)
        sourceLabel.font = Theme.font(.caption1, weight: .medium)
        sourceLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        rangeLabel.font = Theme.font(.footnote, monospacedDigits: true)
        rangeLabel.textColor = .secondaryLabel
        durationLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        for label in [rangeLabel, titleLabel, sourceLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        for label in [durationLabel, sourceLabel] { label.setContentHuggingPriority(.required, for: .horizontal) }
        for view in [titleLabel, sourceLabel] { topLine.addArrangedSubview(view) }
        for view in [rangeLabel, durationLabel] { bottomLine.addArrangedSubview(view) }
        let lines = UIStackView(arrangedSubviews: [topLine, bottomLine])
        lines.axis = .vertical
        lines.spacing = 5
        addArrangedSubview(icon)
        addArrangedSubview(lines)
        spacing = 12
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Matches the visual order (source if shown, time range, duration) while running.
    override var accessibilityValue: String? {
        get { [sourceLabel, rangeLabel, durationLabel].compactMap(\.text).joined(separator: ", ") }
        set {}
    }

    func configure(_ record: Record) {
        accessibilityLabel = record.title
        accessibilityTraits = record.endedAt == nil ? [.button, .updatesFrequently] : .button
        icon.configure(record.visual)
        titleLabel.text = record.title
        sourceLabel.text = record.source
        sourceLabel.textColor = record.sourceTint ?? .secondaryLabel
        sourceLabel.hide(when: record.source == nil)
        rangeLabel.text = record.timeRange
        durationLabel.configure(startedAt: record.startedAt, endedAt: record.endedAt)
        durationLabel.textColor = record.endedAt == nil ? Theme.runningTime : .secondaryLabel
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        alignment = stacks ? .top : .center
        for line in [topLine, bottomLine] {
            line.axis = stacks ? .vertical : .horizontal
            line.alignment = stacks ? .leading : .firstBaseline
            line.spacing = stacks ? 5 : 8
        }
    }
}
