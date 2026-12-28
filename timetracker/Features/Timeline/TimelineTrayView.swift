import SnapKit
import UIKit

enum TimelineTraySegment: Int {
    case unscheduled = 0
    case inbox = 1
}

/// One draggable, tappable chip displayed in either the All-Day row or the Tray strip.
struct TimelineTrayChip: Equatable {
    let id: String
    let symbolName: String
    let tint: UIColor
    let title: String
    var isCompleted = false
    let identifier: String
    var hint: String?
    var makeDragPayload: (() -> TimelineDragPayload)?
    var onTap: (() -> Void)?
    var makeActions: () -> [RowAction] = { [] }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.symbolName == rhs.symbolName && lhs.title == rhs.title
            && lhs.isCompleted == rhs.isCompleted && lhs.identifier == rhs.identifier && lhs.hint == rhs.hint
    }
}

/// Fixed non-scrolling tray above the timeline: optional All-Day row,
/// spring-loaded "Unscheduled | Inbox" segmented control + Undo button,
/// horizontal draggable item strip, and optional Replan banner.
final class TimelineTrayView: UIView, UIDropInteractionDelegate {
    var selectedSegment: TimelineTraySegment = .unscheduled {
        didSet {
            guard oldValue != selectedSegment else { return }
            segmentedControl.selectedSegmentIndex = selectedSegment.rawValue
            reloadTrayStrip()
        }
    }

    var onTapUndo: (() -> Void)?
    var onTapReplan: (() -> Void)?
    var onDropOntoTray: ((TimelineDragPayload, TimelineTraySegment) -> Void)?

    private let allDayRow = UIStackView()
    private let allDayStrip = TimelineChipStripView(leadingInset: 0)
    private let segmentedControl = UISegmentedControl(items: ["", ""])
    private let undoButton = PressableButton()
    private let trayStrip = TimelineChipStripView(leadingInset: 12)
    private let emptyLabel = UILabel()
    private let replanContainer = UIView()
    private let replanButton = PressableButton()
    private let dropHighlightView = UIView()

    private var unscheduledChips: [TimelineTrayChip] = []
    private var inboxChips: [TimelineTrayChip] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground

        dropHighlightView.isUserInteractionEnabled = false
        dropHighlightView.layer.cornerRadius = 12
        dropHighlightView.layer.cornerCurve = .continuous
        dropHighlightView.layer.borderWidth = 2
        dropHighlightView.alpha = 0
        addSubview(dropHighlightView)
        dropHighlightView.snp.makeConstraints { $0.edges.equalToSuperview().inset(4) }
        updateDropHighlightAppearance()

        let allDayLabel = UILabel()
        allDayLabel.font = Theme.font(.caption1, weight: .semibold)
        allDayLabel.textColor = .secondaryLabel
        allDayLabel.text = AppStrings.localized("timeline.allDay")
        allDayLabel.adjustsFontForContentSizeCategory = true
        allDayLabel.setContentHuggingPriority(.required, for: .horizontal)
        allDayLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        allDayStrip.accessibilityIdentifier = "timeline.allDay.list"
        allDayStrip.snp.makeConstraints { $0.height.equalTo(Theme.minimumTarget) }
        allDayRow.alignment = .center
        allDayRow.spacing = 8
        allDayRow.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
        allDayRow.isLayoutMarginsRelativeArrangement = true
        allDayRow.addArrangedSubview(allDayLabel)
        allDayRow.addArrangedSubview(allDayStrip)
        allDayRow.isHidden = true

        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.isSpringLoaded = true
        segmentedControl.accessibilityIdentifier = "timeline.tray.segment"
        segmentedControl.addAction(UIAction { [weak self] _ in
            guard let self, let seg = TimelineTraySegment(rawValue: segmentedControl.selectedSegmentIndex) else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            selectedSegment = seg
        }, for: .valueChanged)

        var undoConfig = UIButton.Configuration.plain()
        undoConfig.image = UIImage(systemName: "arrow.uturn.backward")
        undoConfig.contentInsets = .zero
        undoButton.configuration = undoConfig
        undoButton.isEnabled = false
        undoButton.accessibilityLabel = AppStrings.localized("timeline.action.undo")
        undoButton.accessibilityIdentifier = "timeline.tray.undo"
        undoButton.addAction(UIAction { [weak self] _ in self?.onTapUndo?() }, for: .primaryActionTriggered)
        undoButton.snp.makeConstraints { $0.size.equalTo(Theme.minimumTarget) }

        let controlsRow = UIStackView(arrangedSubviews: [segmentedControl, undoButton])
        controlsRow.alignment = .center
        controlsRow.spacing = 8
        controlsRow.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 8)
        controlsRow.isLayoutMarginsRelativeArrangement = true

        trayStrip.accessibilityIdentifier = "timeline.tray.items"
        emptyLabel.font = Theme.font(.footnote)
        emptyLabel.textColor = .tertiaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.isUserInteractionEnabled = false
        let stripContainer = UIView()
        stripContainer.addSubview(trayStrip)
        stripContainer.addSubview(emptyLabel)
        trayStrip.snp.makeConstraints { $0.edges.equalToSuperview(); $0.height.equalTo(Theme.minimumTarget) }
        emptyLabel.snp.makeConstraints { $0.centerY.equalToSuperview(); $0.horizontalEdges.equalToSuperview().inset(16) }

        var replanConfig = UIButton.Configuration.tinted()
        replanConfig.image = UIImage(systemName: "calendar.badge.clock")
        replanConfig.imagePadding = 6
        replanConfig.cornerStyle = .capsule
        replanConfig.baseBackgroundColor = .systemOrange
        replanConfig.baseForegroundColor = .systemOrange
        replanButton.configuration = replanConfig
        replanButton.accessibilityIdentifier = "timeline.replan.open"
        replanButton.addAction(UIAction { [weak self] _ in self?.onTapReplan?() }, for: .primaryActionTriggered)
        replanContainer.addSubview(replanButton)
        replanButton.snp.makeConstraints {
            $0.verticalEdges.equalToSuperview()
            $0.horizontalEdges.equalToSuperview().inset(12)
            $0.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        replanContainer.isHidden = true

        let rootStack = UIStackView(arrangedSubviews: [allDayRow, controlsRow, stripContainer, replanContainer])
        rootStack.axis = .vertical
        rootStack.spacing = 6
        addSubview(rootStack)
        rootStack.snp.makeConstraints { $0.verticalEdges.equalToSuperview().inset(8); $0.horizontalEdges.equalToSuperview() }

        let hairline = UIView()
        hairline.backgroundColor = .separator
        addSubview(hairline)
        hairline.snp.makeConstraints { $0.horizontalEdges.bottom.equalToSuperview(); $0.height.equalTo(0.5) }

        addInteraction(UIDropInteraction(delegate: self))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateDropHighlightAppearance() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(
        allDayChips: [TimelineTrayChip],
        unscheduledChips: [TimelineTrayChip],
        inboxChips: [TimelineTrayChip],
        unfinishedCount: Int,
        canUndo: Bool
    ) {
        self.unscheduledChips = unscheduledChips
        self.inboxChips = inboxChips
        segmentedControl.setTitle(String(format: AppStrings.localized("timeline.tray.unscheduledFormat"), unscheduledChips.count), forSegmentAt: 0)
        segmentedControl.setTitle(String(format: AppStrings.localized("timeline.tray.inboxFormat"), inboxChips.count), forSegmentAt: 1)
        setUndoEnabled(canUndo)
        allDayRow.hide(when: allDayChips.isEmpty)
        allDayStrip.apply(allDayChips)
        reloadTrayStrip()
        replanContainer.hide(when: unfinishedCount == 0)
        if unfinishedCount > 0 {
            replanButton.configuration?.title = String(format: AppStrings.localized("timeline.replan.bannerFormat"), unfinishedCount)
        }
    }

    func setUndoEnabled(_ canUndo: Bool) {
        undoButton.isEnabled = canUndo
        undoButton.accessibilityTraits = canUndo ? .button : [.button, .notEnabled]
    }

    private func reloadTrayStrip() {
        let chips = selectedSegment == .unscheduled ? unscheduledChips : inboxChips
        trayStrip.apply(chips)
        emptyLabel.isHidden = chips.isEmpty == false
        if chips.isEmpty {
            emptyLabel.text = AppStrings.localized(selectedSegment == .unscheduled ? "timeline.tray.unscheduled.empty" : "timeline.tray.inbox.empty")
        }
    }

    private func updateDropHighlightAppearance() {
        let color = UIColor.tintColor.resolvedColor(with: traitCollection)
        dropHighlightView.layer.borderColor = color.cgColor
        dropHighlightView.backgroundColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.18 : 0.10)
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        UIView.animate(withDuration: 0.15) { self.dropHighlightView.alpha = highlighted ? 1 : 0 }
    }

    // MARK: - UIDropInteractionDelegate

    func dropInteraction(_: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        TimelineDragPayload.from(session)?.draggedLineID != nil
    }

    func dropInteraction(_: UIDropInteraction, sessionDidEnter _: any UIDropSession) { setDropHighlighted(true) }
    func dropInteraction(_: UIDropInteraction, sessionDidExit _: any UIDropSession) { setDropHighlighted(false) }
    func dropInteraction(_: UIDropInteraction, sessionDidEnd _: any UIDropSession) { setDropHighlighted(false) }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        guard let payload = TimelineDragPayload.from(session) else { return UIDropProposal(operation: .forbidden) }
        switch payload.source {
        case .scheduledLine: return UIDropProposal(operation: .move)
        case .unscheduledLine: return UIDropProposal(operation: selectedSegment == .inbox ? .move : .cancel)
        case .inboxItem, .dueTask: return UIDropProposal(operation: .forbidden)
        }
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: any UIDropSession) {
        setDropHighlighted(false)
        if let payload = TimelineDragPayload.from(session) { onDropOntoTray?(payload, selectedSegment) }
    }
}

/// Reusable horizontal draggable chip strip shared by both the All-Day bar and the Tray.
private final class TimelineChipStripView: UICollectionView,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    UICollectionViewDragDelegate
{
    private var chips: [TimelineTrayChip] = []
    private let chipRegistration = UICollectionView.CellRegistration<TrayChipCell, TimelineTrayChip> { cell, _, chip in
        cell.configure(chip)
    }

    init(leadingInset: CGFloat) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 0, left: leadingInset, bottom: 0, right: 12)
        super.init(frame: .zero, collectionViewLayout: layout)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        alwaysBounceHorizontal = true
        dataSource = self
        delegate = self
        dragDelegate = self
        dragInteractionEnabled = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.collectionViewLayout.invalidateLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ newChips: [TimelineTrayChip]) {
        guard chips != newChips else { return }
        chips = newChips
        reloadData()
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { chips.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        collectionView.dequeueConfiguredReusableCell(using: chipRegistration, for: indexPath, item: chips[indexPath.item])
    }

    func collectionView(_: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let font = Theme.font(.subheadline, weight: .medium)
        let textW = ceil((chips[indexPath.item].title as NSString).size(withAttributes: [.font: font]).width)
        let maxW: CGFloat = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 240 : 200
        return CGSize(width: min(maxW, max(72, textW + 46)), height: Theme.minimumTarget)
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) { chips[indexPath.item].onTap?() }

    func collectionView(_: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point _: CGPoint) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first else { return nil }
        let actions = chips[indexPath.item].makeActions()
        return actions.isEmpty ? nil : UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in RowAction.menu(actions) }
    }

    func collectionView(_: UICollectionView, itemsForBeginning _: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let chip = chips[indexPath.item]
        return chip.makeDragPayload.map { [$0().makeDragItem(title: chip.title)] } ?? []
    }
}

private final class TrayChipCell: UICollectionViewCell {
    private let pill = UIView()
    private let icon = IconView(.footnote)
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.backgroundColor = .secondarySystemBackground
        pill.layer.cornerRadius = 12
        pill.layer.cornerCurve = .continuous
        contentView.addSubview(pill)
        pill.snp.makeConstraints { $0.verticalEdges.equalToSuperview().inset(3); $0.horizontalEdges.equalToSuperview() }

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        let stack = UIStackView(arrangedSubviews: [icon, titleLabel])
        stack.alignment = .center
        stack.spacing = 4
        pill.addSubview(stack)
        stack.snp.makeConstraints { $0.horizontalEdges.equalToSuperview().inset(8); $0.centerY.equalToSuperview() }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isHighlighted: Bool { didSet { pill.alpha = isHighlighted ? 0.65 : 1 } }

    func configure(_ chip: TimelineTrayChip) {
        icon.configure(symbol: chip.symbolName, tint: chip.isCompleted ? chip.tint.withAlphaComponent(0.5) : chip.tint)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(.subheadline, weight: .medium),
            .foregroundColor: chip.isCompleted ? UIColor.secondaryLabel : .label,
        ]
        if chip.isCompleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedText = NSAttributedString(string: chip.title, attributes: attrs)
        accessibilityIdentifier = chip.identifier
        accessibilityLabel = chip.title
        accessibilityHint = chip.hint
        accessibilityCustomActions = chip.makeActions().accessibilityCustomActions
    }
}

/// Column header bar pinned above the timeline ("计划" and optionally "实际").
final class TimelineColumnHeaderView: UIView {
    private let planLabel = UILabel()
    private let actualLabel = UILabel()
    private let hairline = UIView()
    private var metrics = DayTimelineColumnMetrics(totalWidth: 320, gutterWidth: 52, showsActualColumn: true)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        for (label, key) in [(planLabel, "timeline.column.plan"), (actualLabel, "timeline.column.actual")] {
            label.font = Theme.font(.caption1, weight: .semibold)
            label.textColor = .secondaryLabel
            label.text = AppStrings.localized(key)
            label.adjustsFontForContentSizeCategory = true
            label.accessibilityTraits = .header
            addSubview(label)
        }
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        addSubview(hairline)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: max(26, ceil(planLabel.font.lineHeight) + 10))
    }

    func apply(_ metrics: DayTimelineColumnMetrics) {
        guard self.metrics != metrics else { return }
        self.metrics = metrics
        actualLabel.isHidden = metrics.showsActualColumn == false
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height - 1
        planLabel.frame = CGRect(x: metrics.planFrameX + 4, y: 0, width: max(20, metrics.planWidth - 8), height: h)
        if let actualX = metrics.actualFrameX, let actualW = metrics.actualWidth {
            actualLabel.frame = CGRect(x: actualX + 4, y: 0, width: max(20, actualW - 8), height: h)
        }
        hairline.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
    }
}
