import SnapKit
import UIKit

struct TimelineTrayChip: Equatable {
    let id: String
    let symbolName: String
    let title: String
    let tint: UIColor
    /// Under the title, when it is due.
    var detail: String?
    var isDue = false
    var isLate = false
    let accessibilityLabel: String
    var isCompleted = false
    var isStruck = false
    let payload: TimelineDragPayload
}

/// Single-row fixed tray: icons with their names below in a horizontal
/// `UICollectionView` (due first), and past a line the unfinished button and Inbox toggle.
final class TimelineTrayView: UIView,
    UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UIDropInteractionDelegate
{
    var onSelectChip: ((TimelineTrayChip) -> Void)?
    var accessibilityActionsForChip: ((TimelineTrayChip) -> [RowAction])?
    var canReturnToInbox: ((UUID) -> Bool)?
    var onTapReplan: (() -> Void)?
    var onDrop: ((TimelineDragPayload, _ toInbox: Bool) -> Void)?
    var onForbiddenInboxDrop: ((UUID) -> Void)?
    var onDragBegin: (() -> Void)?
    var onDragEnd: (() -> Void)?

    private let collectionView: UICollectionView
    private let titleLabel = gutterLabel()
    private let emptyLabel = UILabel()
    private let unfinishedButton = StripButton(type: .system)
    private let inboxButton = StripButton(type: .system)
    private lazy var itemReg = UICollectionView.CellRegistration<TrayItemCell, TimelineTrayChip> { [weak self] cell, _, chip in
        // Two always fit, whatever their names, unless larger text would leave nothing of these.
        let width = (self?.collectionView.bounds.width ?? 0) - 12
        cell.maxWidth = floor(cell.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? width : width / 2)
        cell.configure(chip, actionsProvider: { [weak self] chip in self?.accessibilityActionsForChip?(chip) ?? [] })
    }

    private var mainItems: [TimelineTrayChip] = []
    private var inboxItems: [TimelineTrayChip] = []
    private var unfinishedCount = 0
    private var lastTrayWidth: CGFloat = 0
    private var gutterWidth: Constraint?

    /// Says what a row above the hours is, where they have their numbers.
    static func gutterLabel() -> UILabel {
        let label = UILabel()
        label.font = Theme.font(.caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .right
        label.numberOfLines = 0
        return label
    }

    private var trayHeight: Constraint?
    private var inboxDropOp: UIDropOperation = .cancel
    private var activeItems: [TimelineTrayChip] { inboxButton.isSelected ? inboxItems : mainItems }

    override init(frame: CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.estimatedItemSize = UICollectionViewFlowLayout.automaticSize
        flow.minimumLineSpacing = 0
        flow.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 4)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: frame)
        backgroundColor = .systemBackground
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        emptyLabel.textColor = .label
        emptyLabel.textAlignment = .center
        collectionView.backgroundColor = .clear
        collectionView.backgroundView = emptyLabel
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.layer.cornerRadius = 10
        collectionView.layer.cornerCurve = .continuous
        collectionView.accessibilityIdentifier = "timeline.tray.items"
        _ = itemReg
        (collectionView.dataSource, collectionView.delegate, collectionView.dragDelegate) = (self, self, self)
        collectionView.dragInteractionEnabled = true
        collectionView.addInteraction(UIDropInteraction(delegate: self))

        unfinishedButton.accessibilityIdentifier = "timeline.replan.open"
        unfinishedButton.isHidden = true
        unfinishedButton.addAction(UIAction { [weak self] _ in self?.onTapReplan?() }, for: .primaryActionTriggered)
        inboxButton.changesSelectionAsPrimaryAction = true
        inboxButton.isSpringLoaded = true
        inboxButton.accessibilityIdentifier = "timeline.tray.inboxToggle"
        inboxButton.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.scrollToStart()
            self?.refreshView()
        }, for: .primaryActionTriggered)
        inboxButton.addInteraction(UIDropInteraction(delegate: self))

        for b in [unfinishedButton, inboxButton] {
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.snp.makeConstraints {
                $0.width.greaterThanOrEqualTo(Theme.minimumTarget)
                $0.height.equalTo(Theme.minimumTarget)
            }
        }
        let divider = UIView()
        divider.backgroundColor = .separator
        let row = UIStackView(arrangedSubviews: [titleLabel, collectionView, divider, unfinishedButton, inboxButton])
        row.alignment = .center
        row.spacing = 16
        row.setCustomSpacing(10, after: titleLabel)
        row.setCustomSpacing(0, after: collectionView)
        titleLabel.snp.makeConstraints { gutterWidth = $0.width.equalTo(0).constraint }
        row.setCustomSpacing(8, after: divider)
        addSubview(row)
        collectionView.snp.makeConstraints { trayHeight = $0.height.equalTo(0).constraint }
        divider.snp.makeConstraints {
            $0.width.equalTo(1)
            $0.height.equalTo(collectionView)
        }
        row.snp.makeConstraints {
            $0.verticalEdges.equalToSuperview()
            $0.height.equalTo(collectionView).offset(16)
            $0.leading.equalToSuperview()
            $0.trailing.equalToSuperview().inset(6)
        }
        let hairline = UIView()
        hairline.backgroundColor = .separator
        addSubview(hairline)
        hairline.snp.makeConstraints {
            $0.horizontalEdges.bottom.equalToSuperview()
            $0.height.equalTo(0.5)
        }
        refreshView()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: Self, _) in
            // The cells have the new size only once the change went down to them, before the layout.
            v.lastTrayWidth = 0
            v.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(main: [TimelineTrayChip], inbox: [TimelineTrayChip], unfinishedCount: Int, gutterWidth: CGFloat) {
        self.gutterWidth?.update(offset: gutterWidth - 6)
        guard main != mainItems || inbox != inboxItems || unfinishedCount != self.unfinishedCount else { return }
        (mainItems, inboxItems, self.unfinishedCount) = (main, inbox, unfinishedCount)
        refreshView()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = collectionView.bounds.width
        guard w > 0, abs(w - lastTrayWidth) > 0.5 else { return }
        lastTrayWidth = w
        refreshView()
    }

    private func refreshView() {
        trayHeight?.update(offset: TrayItemCell.height(compatibleWith: traitCollection))
        unfinishedButton.hide(when: unfinishedCount == 0)
        if unfinishedCount > 0 {
            let title = String(format: AppStrings.localized("timeline.tray.unfinishedFormat"), unfinishedCount)
            applyButton(unfinishedButton, symbol: nil, title: title, tint: .systemOrange, foreground: .label, tinted: true, bordered: false)
            unfinishedButton.accessibilityLabel = title
        }
        updateInboxButton()
        titleLabel.text = inboxButton.isSelected ? AppStrings.inbox : AppStrings.localized("timeline.tray.title")
        emptyLabel.font = Theme.font(.footnote, compatibleWith: traitCollection)
        emptyLabel.text = AppStrings.localized(inboxButton.isSelected ? "timeline.tray.inbox.empty" : "timeline.tray.empty")
        emptyLabel.isHidden = !activeItems.isEmpty
        collectionView.reloadData()
        // The collection view keeps its place even when the new items end before it.
        collectionView.layoutIfNeeded()
        collectionView.contentOffset.x = min(collectionView.contentOffset.x, max(0, collectionView.contentSize.width - collectionView.bounds.width))
    }

    func revealLine(_ lineID: UUID) {
        guard let index = activeItems.firstIndex(where: { $0.payload.draggedLineID == lineID }) else { return }
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: true)
    }

    func scrollToStart() { collectionView.setContentOffset(.zero, animated: false) }

    private func updateInboxButton() {
        let (forbidden, targeted) = (inboxDropOp == .forbidden, inboxDropOp == .move)
        applyButton(inboxButton, symbol: forbidden ? "nosign" : (inboxButton.isSelected ? "tray.fill" : "tray"), title: "\(inboxItems.count)", tint: forbidden ? .secondaryLabel : nil, tinted: forbidden || inboxButton.isSelected || targeted, bordered: targeted)
        inboxButton.accessibilityLabel = "\(AppStrings.inbox), \(inboxItems.count)"
    }

    private func applyButton(_ button: UIButton, symbol: String?, title: String, tint: UIColor?, foreground: UIColor? = nil, tinted: Bool, bordered: Bool) {
        var config: UIButton.Configuration = tinted ? .tinted() : .plain()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = tint
        config.baseForegroundColor = foreground ?? tint
        config.image = symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)) }
        config.imagePadding = 3
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        config.background.strokeColor = bordered ? .tintColor : nil
        config.background.strokeWidth = bordered ? 1.5 : 0
        button.configuration = config
    }

    private func updateDropVisual(for interaction: UIDropInteraction, op: UIDropOperation) {
        if interaction.view === inboxButton {
            guard inboxDropOp != op else { return }
            inboxDropOp = op
            updateInboxButton()
        } else {
            let targeted = op == .move
            guard (collectionView.layer.borderWidth > 0) != targeted else { return }
            let color = UIColor.tintColor.resolvedColor(with: traitCollection)
            collectionView.layer.borderWidth = targeted ? 1.5 : 0
            collectionView.layer.borderColor = targeted ? color.cgColor : nil
            collectionView.backgroundColor = targeted ? color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.18 : 0.10) : .clear
        }
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { activeItems.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell { cv.dequeueConfiguredReusableCell(using: itemReg, for: ip, item: activeItems[ip.item]) }
    func collectionView(_: UICollectionView, shouldSelectItemAt ip: IndexPath) -> Bool {
        onSelectChip?(activeItems[ip.item])
        return false
    }

    func collectionView(_: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point _: CGPoint) -> UIContextMenuConfiguration? {
        guard collectionView.panGestureRecognizer.numberOfTouches == 0, let chip = indexPaths.first.map({ activeItems[$0.item] }) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in RowAction.menu(self?.accessibilityActionsForChip?(chip) ?? []) }
    }

    func collectionView(_: UICollectionView, itemsForBeginning _: any UIDragSession, at ip: IndexPath) -> [UIDragItem] {
        let chip = activeItems[ip.item]
        var payload = chip.payload
        if let lineID = payload.draggedLineID { payload.canReturnToInbox = canReturnToInbox?(lineID) ?? false }
        return [payload.makeDragItem(title: chip.title, symbolName: chip.symbolName, tint: chip.tint)]
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) {
        onDragBegin?()
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) { onDragEnd?() }

    func dropInteraction(_: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { TimelineDragPayload.from(session)?.draggedLineID != nil }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit _: any UIDropSession) { updateDropVisual(for: interaction, op: .cancel) }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
        updateDropVisual(for: interaction, op: .cancel)
        if interaction.view === inboxButton || inboxButton.isSelected, let payload = TimelineDragPayload.from(session), !payload.canReturnToInbox,
           let lineID = payload.draggedLineID, let target = interaction.view,
           // The button alone takes what is above and below it as well.
           point(inside: session.location(in: self), with: nil), target.point(inside: session.location(in: target), with: nil)
        {
            onForbiddenInboxDrop?(lineID)
        }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        let toInbox = interaction.view === inboxButton || inboxButton.isSelected
        let op: UIDropOperation = if let payload = TimelineDragPayload.from(session) {
            toInbox ? (payload.canReturnToInbox ? .move : .forbidden) : (payload.isScheduledLine ? .move : .cancel)
        } else { .forbidden }
        updateDropVisual(for: interaction, op: op)
        return UIDropProposal(operation: op)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        updateDropVisual(for: interaction, op: .cancel)
        guard let payload = TimelineDragPayload.from(session) else { return }
        let toInbox = interaction.view === inboxButton || inboxButton.isSelected
        if toInbox ? payload.canReturnToInbox : (payload.draggedLineID != nil) { onDrop?(payload, toInbox) }
    }

    /// Takes touches from the top to the bottom of the strip that it is in, and half of the way to the next one.
    private final class StripButton: UIButton {
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            super.point(inside: CGPoint(x: min(max(point.x, 0), bounds.width - 1), y: bounds.midY), with: event) && (-8 ..< bounds.width + 8).contains(point.x)
        }
    }

    private final class TrayItemCell: UICollectionViewCell {
        private static let circleSize: CGFloat = 36
        private static let spacing: CGFloat = 4

        var maxWidth: CGFloat = 0
        private let iconView = UIImageView()
        private let titleLabel = UILabel()
        private let detailLabel = UILabel()

        /// An icon and two lines below it.
        static func height(compatibleWith traits: UITraitCollection) -> CGFloat {
            circleSize + spacing + 2 * ceil(Theme.font(.caption1, compatibleWith: traits).lineHeight)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            iconView.contentMode = .center
            iconView.backgroundColor = .secondarySystemBackground
            iconView.layer.cornerRadius = Self.circleSize / 2
            iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            for label in [titleLabel, detailLabel] { label.textAlignment = .center }
            let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, detailLabel])
            stack.axis = .vertical
            stack.alignment = .center
            stack.setCustomSpacing(Self.spacing, after: iconView)
            contentView.addSubview(stack)
            iconView.snp.makeConstraints { $0.size.equalTo(Self.circleSize) }
            stack.snp.makeConstraints {
                $0.top.equalToSuperview()
                $0.horizontalEdges.equalToSuperview().inset(6)
                $0.bottom.lessThanOrEqualToSuperview()
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

        override func preferredLayoutAttributesFitting(_ attrs: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
            let fitted = super.preferredLayoutAttributesFitting(attrs)
            // When it is due is never cut.
            let detailWidth = detailLabel.isHidden ? 0 : ceil(detailLabel.intrinsicContentSize.width) + 12
            fitted.size = CGSize(width: min(max(maxWidth, detailWidth), max(60, ceil(fitted.size.width))), height: Self.height(compatibleWith: traitCollection))
            return fitted
        }

        func configure(_ chip: TimelineTrayChip, actionsProvider: @escaping (TimelineTrayChip) -> [RowAction]) {
            let font = Theme.font(.caption1, weight: .medium, compatibleWith: traitCollection)
            iconView.image = UIImage(systemName: chip.symbolName)
            iconView.tintColor = chip.isCompleted ? chip.tint.withAlphaComponent(0.5) : chip.tint
            titleLabel.numberOfLines = chip.detail == nil ? 2 : 1
            titleLabel.preferredMaxLayoutWidth = chip.detail == nil ? ceil(font.pointSize * 6.5) : 0
            titleLabel.attributedText = .strikethrough(chip.title, completed: chip.isStruck, font: font, color: chip.isCompleted ? .secondaryLabel : .label)
            let detail = chip.detail ?? ""
            (detailLabel.font, detailLabel.textColor) = (Theme.font(.caption1, compatibleWith: traitCollection), chip.isLate ? .systemRed : .secondaryLabel)
            detailLabel.attributedText = chip.isDue
                ? TimelineLinePresentation.Due.flagged(detail, font: detailLabel.font, color: detailLabel.textColor)
                : NSAttributedString(string: detail)
            detailLabel.isHidden = chip.detail == nil
            accessibilityIdentifier = chip.id
            accessibilityLabel = chip.accessibilityLabel
            accessibilityTraits = .button
            accessibilityCustomActionsBlock = { actionsProvider(chip).accessibilityCustomActions }
        }
    }
}

/// The events of the day in a row of their own above the hours, as in a calendar.
/// They are no tasks, so they have no circle and are not dragged.
final class TimelineAllDayView: UIView {
    var onSelect: (() -> Void)?
    private var shown: (titles: [String], gutterWidth: CGFloat) = ([], 0)
    private let label = TimelineTrayView.gutterLabel()
    private let scrollView = UIScrollView()
    private let events = UIStackView()
    /// Three rows, and half of the next to show that there are more.
    private static let maximumHeight = 3.5 * Theme.minimumTarget

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        label.text = AppStrings.localized("timeline.allDay")
        events.axis = .vertical
        for view in [label, scrollView] { addSubview(view) }
        scrollView.addSubview(events)
        events.snp.makeConstraints {
            $0.edges.width.equalToSuperview()
            $0.height.equalTo(scrollView.frameLayoutGuide).priority(.high)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(titles: [String], gutterWidth: CGFloat) {
        guard shown != (titles, gutterWidth) else { return }
        shown = (titles, gutterWidth)
        isHidden = titles.isEmpty
        events.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for title in titles {
            var configuration = UIButton.Configuration.gray()
            configuration.title = title
            configuration.baseForegroundColor = .label
            // Not larger than the hours below.
            configuration.titleTextAttributesTransformer = .init { [weak self] in
                $0.merging(.init([.font: Theme.font(.footnote, compatibleWith: self?.traitCollection)]))
            }
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.background.cornerRadius = 6
            // The bar is lower than its button.
            configuration.background.backgroundInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.onSelect?() })
            button.contentHorizontalAlignment = .leading
            button.accessibilityLabel = "\(title), \(label.text ?? "")"
            button.accessibilityIdentifier = "timeline.allDay.event"
            button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }
            events.addArrangedSubview(button)
        }
        label.snp.remakeConstraints {
            $0.leading.equalToSuperview()
            $0.width.equalTo(gutterWidth - 6)
            $0.centerY.equalToSuperview()
        }
        scrollView.snp.remakeConstraints {
            $0.verticalEdges.equalToSuperview()
            $0.height.lessThanOrEqualTo(Self.maximumHeight)
            $0.leading.equalToSuperview().offset(gutterWidth)
            $0.trailing.equalToSuperview().inset(8)
        }
    }
}
