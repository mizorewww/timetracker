import SnapKit
import UIKit

struct TimelineTrayChip: Equatable {
    let id: String
    let symbolName: String
    let title: String
    let tint: UIColor
    var isCompleted = false
    var isStruck = false
    let payload: TimelineDragPayload
}

/// Single-row fixed tray: horizontal `UICollectionView` (unscheduled first, then
/// all-day), trailing unfinished button, and fixed rightmost Inbox toggle.
final class TimelineTrayView: UIView,
    UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UIDropInteractionDelegate
{
    enum StripItem: Equatable {
        /// Plain text, for a heading and for a countdown, which cannot be planned.
        case label(String)
        case chip(TimelineTrayChip)
    }

    var onSelectChip: ((TimelineTrayChip) -> Void)?
    var accessibilityActionsForChip: ((TimelineTrayChip) -> [RowAction])?
    var canReturnToInbox: ((UUID) -> Bool)?
    var onTapReplan: (() -> Void)?
    var onDrop: ((TimelineDragPayload, _ toInbox: Bool) -> Void)?
    var onForbiddenInboxDrop: (() -> Void)?
    var onDragBegin: (() -> Void)?
    var onDragEnd: (() -> Void)?

    private let collectionView: UICollectionView
    private let emptyLabel = UILabel()
    private let unfinishedButton = UIButton(type: .system)
    private let inboxButton = UIButton(type: .system)
    private lazy var itemReg = UICollectionView.CellRegistration<TrayItemCell, StripItem> { [weak self] cell, _, item in
        // The next one still shows beside the longest.
        cell.maxWidth = floor((self?.collectionView.bounds.width ?? 0) * 0.85)
        cell.configure(item, actionsProvider: { [weak self] chip in self?.accessibilityActionsForChip?(chip) ?? [] })
    }

    private var mainItems: [StripItem] = []
    private var inboxItems: [StripItem] = []
    private var unfinishedCount = 0
    private var lastTrayWidth: CGFloat = 0
    private var inboxDropOp: UIDropOperation = .cancel
    private var activeItems: [StripItem] { inboxButton.isSelected ? inboxItems : mainItems }

    override init(frame: CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.estimatedItemSize = UICollectionViewFlowLayout.automaticSize
        flow.minimumLineSpacing = 6
        flow.sectionInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 4)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: frame)
        backgroundColor = .systemBackground
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        emptyLabel.textColor = .tertiaryLabel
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
            b.snp.makeConstraints { $0.width.greaterThanOrEqualTo(Theme.minimumTarget) }
        }
        let row = UIStackView(arrangedSubviews: [collectionView, unfinishedButton, inboxButton])
        row.spacing = 4
        addSubview(row)
        row.snp.makeConstraints {
            $0.height.equalTo(Theme.minimumTarget)
            $0.top.equalToSuperview().inset(14)
            $0.bottom.equalToSuperview().inset(6)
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
            v.collectionView.collectionViewLayout.invalidateLayout()
            v.refreshView()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(main: [StripItem], inbox: [StripItem], unfinishedCount: Int) {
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
        unfinishedButton.hide(when: unfinishedCount == 0)
        if unfinishedCount > 0 {
            let title = String(format: AppStrings.localized("timeline.tray.unfinishedFormat"), unfinishedCount)
            applyButton(unfinishedButton, symbol: nil, title: title, tint: .systemOrange, foreground: .label, tinted: true, bordered: false)
            unfinishedButton.accessibilityLabel = title
        }
        updateInboxButton()
        emptyLabel.font = Theme.font(.footnote, compatibleWith: traitCollection)
        emptyLabel.text = AppStrings.localized(inboxButton.isSelected ? "timeline.tray.inbox.empty" : "timeline.tray.empty")
        emptyLabel.isHidden = !activeItems.isEmpty
        collectionView.reloadData()
        // The collection view keeps its place even when the new items end before it.
        collectionView.layoutIfNeeded()
        collectionView.contentOffset.x = min(collectionView.contentOffset.x, max(0, collectionView.contentSize.width - collectionView.bounds.width))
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
    func collectionView(_: UICollectionView, shouldHighlightItemAt ip: IndexPath) -> Bool { if case .chip = activeItems[ip.item] { true } else { false } }

    func collectionView(_: UICollectionView, shouldSelectItemAt ip: IndexPath) -> Bool {
        if case let .chip(chip) = activeItems[ip.item] { onSelectChip?(chip) }
        return false
    }

    func collectionView(_: UICollectionView, itemsForBeginning _: any UIDragSession, at ip: IndexPath) -> [UIDragItem] {
        guard case let .chip(chip) = activeItems[ip.item] else { return [] }
        var payload = chip.payload
        if let lineID = payload.draggedLineID { payload.canReturnToInbox = canReturnToInbox?(lineID) ?? false }
        return [payload.makeDragItem(title: chip.title, symbolName: chip.symbolName, tint: chip.tint)]
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) {
        UndoToast.dismiss(in: window)
        onDragBegin?()
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) { onDragEnd?() }

    func dropInteraction(_: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { TimelineDragPayload.from(session)?.draggedLineID != nil }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit _: any UIDropSession) { updateDropVisual(for: interaction, op: .cancel) }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
        updateDropVisual(for: interaction, op: .cancel)
        if interaction.view === inboxButton, let payload = TimelineDragPayload.from(session), !payload.canReturnToInbox,
           inboxButton.bounds.contains(session.location(in: inboxButton))
        {
            onForbiddenInboxDrop?()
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

    private final class TrayItemCell: UICollectionViewCell {
        var maxWidth: CGFloat = 0

        override func preferredLayoutAttributesFitting(_ attrs: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
            let fitted = super.preferredLayoutAttributesFitting(attrs)
            fitted.size = CGSize(width: min(maxWidth, ceil(fitted.size.width)), height: Theme.minimumTarget)
            return fitted
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            accessibilityCustomActionsBlock = nil
        }

        func configure(_ item: StripItem, actionsProvider: @escaping (TimelineTrayChip) -> [RowAction]) {
            isAccessibilityElement = true
            var content = UIListContentConfiguration.cell()
            content.axesPreservingSuperviewLayoutMargins = []
            content.imageToTextPadding = 5
            content.textProperties.numberOfLines = 1
            var bg = UIBackgroundConfiguration.clear()
            accessibilityIdentifier = nil
            accessibilityCustomActionsBlock = nil
            switch item {
            case let .label(text):
                content.directionalLayoutMargins = .init(top: 0, leading: 2, bottom: 0, trailing: 2)
                content.attributedText = .strikethrough(text, completed: false, font: Theme.font(.caption1, weight: .semibold, compatibleWith: traitCollection), color: .secondaryLabel)
                accessibilityLabel = text
                accessibilityTraits = .staticText
            case let .chip(chip):
                content.directionalLayoutMargins = .init(top: 0, leading: 10, bottom: 0, trailing: 10)
                content.image = UIImage(systemName: chip.symbolName, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium))
                content.imageProperties.tintColor = chip.isCompleted ? chip.tint.withAlphaComponent(0.5) : chip.tint
                content.attributedText = .strikethrough(chip.title, completed: chip.isStruck, font: Theme.font(.subheadline, weight: .medium, compatibleWith: traitCollection), color: chip.isCompleted ? .secondaryLabel : .label)
                bg.backgroundColor = .secondarySystemBackground
                bg.cornerRadius = 10
                bg.backgroundInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
                accessibilityIdentifier = chip.id
                accessibilityLabel = chip.title
                accessibilityTraits = .button
                accessibilityCustomActionsBlock = { actionsProvider(chip).accessibilityCustomActions }
            }
            contentConfiguration = content
            backgroundConfiguration = bg
        }
    }
}
