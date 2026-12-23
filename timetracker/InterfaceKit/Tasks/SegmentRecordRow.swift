import UIKit

extension ListRow {
    /// One ledger record: tap opens its task; the ellipsis and the context
    /// menu edit, repeat or delete it. `entry` overrides the stored segment
    /// with the visible part of it.
    static func segmentRecord(
        id: String,
        segment: TimeSegment,
        entry: AnalyticsTimelineEntry? = nil,
        context: SceneContext,
        presenter: UIViewController,
        openTask: @escaping (UUID) -> Void
    ) -> ListRow {
        let store = context.store
        let task = store.task(for: segment.taskID)
        let taskID = segment.taskID
        let hasPage = store.isTaskDetailRouteValid(taskID)
        let visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        let source: (title: String, tint: UIColor) = switch segment.source {
        case .pomodoro: (AppStrings.pomodoro, Theme.focus)
        case .manual: (AppStrings.localized("source.manual"), .systemOrange)
        default: (AppStrings.localized("source.timer"), .secondaryLabel)
        }
        let record = SegmentRecordView.Record(
            id: segment.id,
            visual: visual,
            title: store.displayTitle(for: segment),
            source: source.title,
            sourceTint: source.tint,
            startedAt: entry?.startedAt ?? segment.startedAt,
            endedAt: entry.map { $0.isRunning ? nil : $0.endedAt } ?? segment.endedAt
        )
        // Left alone while nothing it shows changes, so an open menu stays open.
        let row = ListRow(
            id: id,
            content: [record, record.timeRange, taskID, hasPage] as [AnyHashable],
            configuration: { _ in
                ViewConfiguration<SegmentRecordView>(minimumHeight: Theme.minimumTarget) { view in
                    view.configure(record)
                    view.accessibilityIdentifier = "timeline.record.\(visual.symbolName).\(segment.id.uuidString)"
                }
            },
            identifier: "home.timeline.entry.\(record.id.uuidString)",
            onSelect: hasPage ? { openTask(taskID) } : nil
        )
        return row.recordMenu(for: record.id, taskID: taskID, context: context, presenter: presenter)
    }

    /// What every ledger record offers, from an ellipsis and a context menu:
    /// edit, repeat or delete.
    func recordMenu(
        for segmentID: UUID,
        taskID: UUID,
        context: SceneContext,
        presenter: UIViewController
    ) -> ListRow {
        let actions = Self.recordActions(segmentID, taskID: taskID, context: context, presenter: presenter)
        let more = UIButton(configuration: .plain())
        more.configuration?.image = UIImage(systemName: "ellipsis")
        more.configuration?.baseForegroundColor = .secondaryLabel
        more.showsMenuAsPrimaryAction = true
        more.menu = RowAction.menu(actions)
        more.accessibilityLabel = AppStrings.localized("common.more")
        more.toolTip = more.accessibilityLabel
        more.accessibilityIdentifier = "timeline.more.\(segmentID.uuidString)"
        more.frame = CGRect(x: 0, y: 0, width: Theme.minimumTarget, height: Theme.minimumTarget)
        var row = self
        row.accessories = [.customView(configuration: .init(
            customView: more, placement: .trailing(), reservedLayoutWidth: .custom(28)
        ))]
        row.menu = actions
        return row
    }

    private static func recordActions(
        _ segmentID: UUID,
        taskID: UUID,
        context: SceneContext,
        presenter: UIViewController
    ) -> [RowAction] {
        let store = context.store
        return [
            RowAction(title: AppStrings.localized("timeline.editSegment"), symbol: "pencil") {
                context.presentationRouter.presentEditSegment(segmentID, using: store)
            },
            RowAction(title: AppStrings.localized("timeline.addSimilarTime"), symbol: "calendar.badge.plus") {
                context.presentationRouter.presentManualTime(taskID: taskID, using: store)
            },
            RowAction(
                title: AppStrings.localized("timeline.deleteSegment"),
                symbol: "trash",
                isDestructive: true
            ) { [weak presenter] in
                guard let baseline = store.segmentEditorDraft(for: segmentID)?.baseline else {
                    context.feedbackRouter.present(SegmentMutationError.inconsistentSession)
                    return
                }
                let impact = SegmentDeletionImpact(baseline: baseline)
                presenter?.confirm(
                    title: impact.confirmationTitle,
                    message: impact.confirmationMessage,
                    actionTitle: impact.confirmationActionTitle
                ) {
                    context.feedbackRouter.perform {
                        try store.deleteSegment(segmentID, expectedBaseline: baseline)
                    }
                }
            },
        ]
    }
}

/// Time range and running duration above the task and how it was recorded.
final class SegmentRecordView: UIStackView {
    struct Record: Hashable {
        let id: UUID
        let visual: TaskVisualPresentation
        let title: String
        let source: String
        let sourceTint: UIColor
        let startedAt: Date
        /// Nil while running.
        let endedAt: Date?

        var timeRange: String {
            let isOpen = endedAt.map { $0 > Date() } ?? true
            let end = isOpen
                ? AppStrings.localized("common.now")
                : TimeDisplayFormatter.hourMinute(endedAt ?? startedAt)
            return "\(TimeDisplayFormatter.hourMinute(startedAt)) - \(end)"
        }
    }

    private let icon = IconTileView(size: 28)
    private let rangeLabel = UILabel()
    private let durationLabel = ElapsedTimeLabel()
    private let titleLabel = UILabel()
    private let sourceLabel = UILabel()
    private let topLine = UIStackView()
    private let bottomLine = UIStackView()

    init() {
        super.init(frame: .zero)
        rangeLabel.font = Theme.font(.footnote, monospacedDigits: true)
        rangeLabel.textColor = .secondaryLabel
        durationLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        titleLabel.font = Theme.font(.subheadline, weight: .medium)
        sourceLabel.font = Theme.font(.caption1, weight: .medium)
        sourceLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        for label in [rangeLabel, titleLabel, sourceLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        for label in [durationLabel, sourceLabel] { label.setContentHuggingPriority(.required, for: .horizontal) }
        for view in [rangeLabel, durationLabel] { topLine.addArrangedSubview(view) }
        for view in [titleLabel, sourceLabel] { bottomLine.addArrangedSubview(view) }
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

    func configure(_ record: Record) {
        let prefix = "home.timeline.entry.\(record.id.uuidString)"
        icon.configure(record.visual)
        rangeLabel.text = record.timeRange
        rangeLabel.accessibilityIdentifier = "\(prefix).timeRange"
        durationLabel.configure(startedAt: record.startedAt, endedAt: record.endedAt)
        durationLabel.textColor = record.endedAt == nil ? .tintColor : .secondaryLabel
        durationLabel.accessibilityIdentifier = "\(prefix).duration"
        titleLabel.text = record.title
        titleLabel.accessibilityIdentifier = "\(prefix).title"
        sourceLabel.text = record.source
        sourceLabel.textColor = record.sourceTint
        sourceLabel.accessibilityIdentifier = "\(prefix).source"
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
