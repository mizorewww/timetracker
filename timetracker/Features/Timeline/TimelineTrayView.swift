import SnapKit
import UIKit

struct TimelineTrayChip: Equatable {
    let id: String
    let symbolName: String
    let tint: UIColor
    let title: String
    var isCompleted = false
    var isAccentPill = false
    var dragPayload: TimelineDragPayload?
    var onTap: (() -> Void)?
    var makeActions: () -> [RowAction] = { [] }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.symbolName == rhs.symbolName && lhs.tint == rhs.tint && lhs.title == rhs.title
            && lhs.isCompleted == rhs.isCompleted && lhs.isAccentPill == rhs.isAccentPill
            && lhs.dragPayload?.durationMinutes == rhs.dragPayload?.durationMinutes
    }
}

/// Single-row (~52 pt) fixed tray above the timeline:
/// leading horizontal scroll strip + trailing Inbox toggle and Undo button.
final class TimelineTrayView: UIView, UIDragInteractionDelegate, UIDropInteractionDelegate {
    private struct Content: Equatable {
        var allDay: [TimelineTrayChip] = []
        var unscheduled: [TimelineTrayChip] = []
        var inbox: [TimelineTrayChip] = []
        var unfinishedCount = 0
    }

    var onTapUndo: (() -> Void)?
    var onTapReplan: (() -> Void)?
    var onDropToUnschedule: ((TimelineDragPayload) -> Void)?
    var onDropToInbox: ((TimelineDragPayload) -> Void)?

    private let scrollView = UIScrollView()
    private let stripStack = UIStackView()
    private let inboxButton = UIButton(type: .system)
    private let undoButton = PressableButton()
    private var content = Content()
    private var dragByButton: [ObjectIdentifier: (TimelineDragPayload, String)] = [:]
    private var isInboxTargeted = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        maximumContentSizeCategory = IconView.maximumContentSizeCategory

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.layer.cornerRadius = 10
        scrollView.layer.cornerCurve = .continuous
        scrollView.accessibilityIdentifier = "timeline.tray.items"
        scrollView.addInteraction(UIDropInteraction(delegate: self))

        stripStack.alignment = .center
        stripStack.spacing = 6
        stripStack.isLayoutMarginsRelativeArrangement = true
        stripStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8)
        scrollView.addSubview(stripStack)
        stripStack.snp.makeConstraints {
            $0.edges.equalTo(scrollView.contentLayoutGuide)
            $0.height.equalTo(scrollView.frameLayoutGuide)
        }

        inboxButton.changesSelectionAsPrimaryAction = true
        inboxButton.isSpringLoaded = true
        inboxButton.accessibilityIdentifier = "timeline.tray.inboxToggle"
        inboxButton.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.updateInboxButton()
            self?.rebuildStrip()
        }, for: .primaryActionTriggered)
        inboxButton.setContentHuggingPriority(.required, for: .horizontal)
        inboxButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        inboxButton.addInteraction(UIDropInteraction(delegate: self))

        var undoConfig = UIButton.Configuration.plain()
        undoConfig.image = UIImage(systemName: "arrow.uturn.backward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        undoConfig.contentInsets = .zero
        undoButton.configuration = undoConfig
        undoButton.accessibilityLabel = AppStrings.localized("timeline.action.undo")
        undoButton.accessibilityIdentifier = "timeline.tray.undo"
        undoButton.isHidden = true
        undoButton.addAction(UIAction { [weak self] _ in self?.onTapUndo?() }, for: .primaryActionTriggered)

        let row = UIStackView(arrangedSubviews: [scrollView, inboxButton, undoButton])
        row.spacing = 4
        addSubview(row)
        row.snp.makeConstraints {
            $0.height.equalTo(Theme.minimumTarget)
            $0.verticalEdges.equalToSuperview().inset(4)
            $0.leading.equalToSuperview()
            $0.trailing.equalToSuperview().inset(8)
        }
        inboxButton.snp.makeConstraints { $0.width.greaterThanOrEqualTo(Theme.minimumTarget) }
        undoButton.snp.makeConstraints { $0.width.equalTo(Theme.minimumTarget) }
        addBottomHairline()
        updateInboxButton()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.rebuildStrip() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(allDayChips: [TimelineTrayChip], unscheduledChips: [TimelineTrayChip], inboxChips: [TimelineTrayChip], unfinishedCount: Int, canUndo: Bool) {
        let next = Content(allDay: allDayChips, unscheduled: unscheduledChips, inbox: inboxChips, unfinishedCount: unfinishedCount)
        let changed = next != content
        content = next
        undoButton.hide(when: !canUndo)
        guard changed else { return }
        updateInboxButton()
        rebuildStrip()
    }

    func setUndoVisible(_ canUndo: Bool) { undoButton.hide(when: !canUndo) }

    private func rebuildStrip() {
        stripStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        dragByButton.removeAll()
        if inboxButton.isSelected {
            content.inbox.forEach { stripStack.addArrangedSubview(makeChipButton($0)) }
        } else {
            if content.unfinishedCount > 0 {
                stripStack.addArrangedSubview(makeChipButton(TimelineTrayChip(
                    id: "timeline.replan.open", symbolName: "calendar.badge.clock", tint: .systemOrange,
                    title: String(format: AppStrings.localized("timeline.tray.unfinishedFormat"), content.unfinishedCount),
                    isAccentPill: true, onTap: { [weak self] in self?.onTapReplan?() }
                )))
            }
            for (key, chips) in [("timeline.allDay", content.allDay), ("timeline.tray.unscheduledLabel", content.unscheduled)] where !chips.isEmpty {
                let label = UILabel()
                label.font = Theme.font(.caption1, weight: .semibold, compatibleWith: traitCollection)
                label.textColor = .secondaryLabel
                label.text = AppStrings.localized(key)
                stripStack.addArrangedSubview(label)
                chips.forEach { stripStack.addArrangedSubview(makeChipButton($0)) }
            }
        }
        if stripStack.arrangedSubviews.isEmpty {
            let empty = UILabel()
            empty.font = Theme.font(.footnote, compatibleWith: traitCollection)
            empty.textColor = .tertiaryLabel
            empty.text = AppStrings.localized(inboxButton.isSelected ? "timeline.tray.inbox.empty" : "timeline.tray.empty")
            stripStack.addArrangedSubview(empty)
        }
    }

    private func makeChipButton(_ chip: TimelineTrayChip) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .medium
        config.baseBackgroundColor = chip.isAccentPill ? chip.tint.withAlphaComponent(0.16) : .secondarySystemBackground
        config.baseForegroundColor = chip.isCompleted ? chip.tint.withAlphaComponent(0.5) : chip.tint
        config.image = UIImage(systemName: chip.symbolName, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium))
        config.imagePadding = 5
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)
        config.titleLineBreakMode = .byTruncatingTail
        var attrs = AttributeContainer([
            .font: Theme.font(.subheadline, weight: chip.isAccentPill ? .semibold : .medium, compatibleWith: traitCollection),
            .foregroundColor: chip.isAccentPill ? chip.tint : (chip.isCompleted ? UIColor.secondaryLabel : .label),
        ])
        if chip.isCompleted { attrs.strikethroughStyle = .single }
        config.attributedTitle = AttributedString(chip.title, attributes: attrs)

        let button = PressableButton(configuration: config)
        button.accessibilityIdentifier = chip.id
        button.accessibilityLabel = chip.title
        let actions = chip.makeActions()
        button.accessibilityCustomActions = actions.accessibilityCustomActions
        if !actions.isEmpty { button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { $0(RowAction.menu(chip.makeActions())?.children ?? []) }]) }
        button.snp.makeConstraints { $0.height.equalTo(Theme.minimumTarget) }
        button.snp.makeConstraints { $0.width.lessThanOrEqualTo(200) }
        if let onTap = chip.onTap { button.addAction(UIAction { _ in onTap() }, for: .primaryActionTriggered) }
        if let payload = chip.dragPayload {
            dragByButton[ObjectIdentifier(button)] = (payload, chip.title)
            let drag = UIDragInteraction(delegate: self)
            drag.isEnabled = true
            button.addInteraction(drag)
        }
        return button
    }

    private func updateInboxButton() {
        var config: UIButton.Configuration = (inboxButton.isSelected || isInboxTargeted) ? .tinted() : .plain()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: inboxButton.isSelected ? "tray.fill" : "tray", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        config.attributedTitle = AttributedString("\(content.inbox.count)", attributes: AttributeContainer([.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        if isInboxTargeted {
            config.background.strokeColor = .tintColor
            config.background.strokeWidth = 1.5
        }
        inboxButton.configuration = config
        inboxButton.accessibilityLabel = "\(AppStrings.inbox), \(content.inbox.count)"
    }

    private func setDropTarget(_ interaction: UIDropInteraction, active: Bool) {
        if interaction.view === inboxButton {
            guard isInboxTargeted != active else { return }
            isInboxTargeted = active
            updateInboxButton()
            return
        }
        let color = UIColor.tintColor.resolvedColor(with: traitCollection)
        scrollView.layer.borderWidth = active ? 1.5 : 0
        scrollView.layer.borderColor = active ? color.cgColor : nil
        scrollView.backgroundColor = active ? color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.18 : 0.10) : .clear
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning _: any UIDragSession) -> [UIDragItem] {
        guard let view = interaction.view, let entry = dragByButton[ObjectIdentifier(view)] else { return [] }
        return [entry.0.makeDragItem(title: entry.1)]
    }

    func dropInteraction(_: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        TimelineDragPayload.from(session)?.draggedLineID != nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        guard let payload = TimelineDragPayload.from(session) else { return UIDropProposal(operation: .forbidden) }
        let isScheduled = if case .scheduledLine = payload.source { true } else { false }
        let accepts = interaction.view === inboxButton || inboxButton.isSelected || isScheduled
        setDropTarget(interaction, active: accepts)
        return UIDropProposal(operation: accepts ? .move : .cancel)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit _: any UIDropSession) { setDropTarget(interaction, active: false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd _: any UIDropSession) { setDropTarget(interaction, active: false) }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        setDropTarget(interaction, active: false)
        guard let payload = TimelineDragPayload.from(session) else { return }
        if interaction.view === inboxButton || inboxButton.isSelected { onDropToInbox?(payload) } else { onDropToUnschedule?(payload) }
    }
}

// MARK: - Column Header ("计划" / "实际", or segmented control at AX sizes on iPhone)

final class TimelineColumnHeaderView: UIView {
    var onSelectColumn: ((DayTimelineColumnMode) -> Void)?

    private let planLabel = UILabel()
    private let actualLabel = UILabel()
    private let segment = UISegmentedControl(items: [AppStrings.localized("timeline.column.plan"), AppStrings.localized("timeline.column.actual")])
    private var metrics = DayTimelineColumnMetrics(totalWidth: 320, gutterWidth: 52, mode: .both)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        for (label, key) in [(planLabel, "timeline.column.plan"), (actualLabel, "timeline.column.actual")] {
            label.font = Theme.font(.caption1, weight: .semibold)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.text = AppStrings.localized(key)
            label.accessibilityTraits = .header
            addSubview(label)
        }
        segment.isSpringLoaded = true
        segment.isHidden = true
        segment.accessibilityIdentifier = "timeline.column.segment"
        segment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            onSelectColumn?(segment.selectedSegmentIndex == 0 ? .planOnly : .actualOnly)
        }, for: .valueChanged)
        addSubview(segment)
        addBottomHairline(alpha: 0.5)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: Self, _) in v.invalidateIntrinsicContentSize() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
        let h = !segment.isHidden
            ? max(32, ceil(segment.intrinsicContentSize.height)) + 10
            : max(26, ceil(Theme.font(.caption1, weight: .semibold, compatibleWith: traitCollection).lineHeight) + 10)
        return CGSize(width: UIView.noIntrinsicMetric, height: h)
    }

    func apply(_ metrics: DayTimelineColumnMetrics, showsToggle: Bool) {
        let toggleChanged = segment.isHidden == showsToggle
        guard self.metrics != metrics || toggleChanged else { return }
        self.metrics = metrics
        segment.isHidden = !showsToggle
        planLabel.isHidden = showsToggle || metrics.plan == nil
        actualLabel.isHidden = showsToggle || metrics.actual == nil
        if showsToggle { segment.selectedSegmentIndex = metrics.mode == .actualOnly ? 1 : 0 }
        if toggleChanged { invalidateIntrinsicContentSize() }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height - 1
        if !segment.isHidden {
            let segH = min(h - 6, max(32, ceil(segment.intrinsicContentSize.height)))
            segment.frame = CGRect(x: 12, y: (h - segH) / 2, width: max(120, bounds.width - 24), height: segH)
        } else {
            for (label, span) in [(planLabel, metrics.plan), (actualLabel, metrics.actual)] {
                if let span { label.frame = CGRect(x: span.x + 4, y: 0, width: max(20, span.width - 8), height: h) }
            }
        }
    }
}

private extension UIView {
    func addBottomHairline(alpha: CGFloat = 1) {
        let hairline = UIView()
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(alpha)
        addSubview(hairline)
        hairline.snp.makeConstraints { $0.horizontalEdges.bottom.equalToSuperview() }
        hairline.snp.makeConstraints { $0.height.equalTo(0.5) }
    }
}
