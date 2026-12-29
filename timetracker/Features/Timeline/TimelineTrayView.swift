import SnapKit
import UIKit

struct TimelineTrayChip: Equatable {
    let id: String
    let symbolName: String
    let title: String
    let tint: UIColor
    var isCompleted = false
    var payload: TimelineDragPayload?
    var isTappable: Bool { payload != nil }
}

/// Single-row (~52 pt) fixed tray: horizontal `UICollectionView` (unscheduled
/// first, then all-day), trailing unfinished button, and fixed rightmost Inbox toggle.
final class TimelineTrayView: UIView,
    UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UIDropInteractionDelegate
{
    enum StripItem: Equatable {
        case label(String)
        case chip(TimelineTrayChip)
    }

    var onSelectChip: ((TimelineTrayChip) -> Void)?
    var accessibilityActionsForChip: ((TimelineTrayChip) -> [RowAction])?
    var onTapReplan: (() -> Void)?
    var onDragEnd: (() -> Void)?
    var onDrop: ((TimelineDragPayload, _ toInbox: Bool) -> Void)?

    private let collectionView: UICollectionView
    private let emptyLabel = UILabel()
    private let unfinishedButton = UIButton(type: .system)
    private let inboxButton = UIButton(type: .system)
    private let hairline = UIView()
    private var itemReg: UICollectionView.CellRegistration<TrayItemCell, StripItem>!
    private var mainItems: [StripItem] = []
    private var inboxItems: [StripItem] = []
    private var unfinishedCount = 0
    private var isStripTargeted = false
    private var isInboxTargeted = false
    private var activeItems: [StripItem] { inboxButton.isSelected ? inboxItems : mainItems }

    override init(frame: CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.estimatedItemSize = UICollectionViewFlowLayout.automaticSize
        flow.minimumInteritemSpacing = 6
        flow.minimumLineSpacing = 6
        flow.sectionInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 8)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: frame)
        backgroundColor = .systemBackground
        maximumContentSizeCategory = IconView.maximumContentSizeCategory

        itemReg = .init { [weak self] cell, _, item in
            let actions = if case let .chip(chip) = item { self?.accessibilityActionsForChip?(chip) ?? [] } else { [RowAction]() }
            cell.configure(item, actions: actions)
        }
        emptyLabel.textColor = .tertiaryLabel
        emptyLabel.textAlignment = .center
        collectionView.backgroundColor = .clear
        collectionView.backgroundView = emptyLabel
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.layer.cornerRadius = 10
        collectionView.layer.cornerCurve = .continuous
        collectionView.accessibilityIdentifier = "timeline.tray.items"
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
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
            $0.verticalEdges.equalToSuperview().inset(4)
            $0.leading.equalToSuperview()
            $0.trailing.equalToSuperview().inset(8)
        }
        hairline.backgroundColor = .separator
        addSubview(hairline)
        refreshView()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: Self, _) in
            v.emptyLabel.font = Theme.font(.footnote, compatibleWith: v.traitCollection)
            v.collectionView.collectionViewLayout.invalidateLayout()
            v.collectionView.reloadData()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        hairline.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
    }

    func configure(main: [StripItem], inbox: [StripItem], unfinishedCount: Int) {
        guard main != mainItems || inbox != inboxItems || unfinishedCount != self.unfinishedCount else { return }
        mainItems = main
        inboxItems = inbox
        self.unfinishedCount = unfinishedCount
        refreshView()
    }

    private func refreshView() {
        unfinishedButton.hide(when: unfinishedCount == 0)
        if unfinishedCount > 0 {
            applyCountButton(unfinishedButton, symbol: "calendar.badge.clock", count: unfinishedCount, tint: .systemOrange, tinted: true, bordered: false)
            unfinishedButton.accessibilityLabel = String(format: AppStrings.localized("timeline.tray.unfinishedFormat"), unfinishedCount)
        }
        applyCountButton(inboxButton, symbol: inboxButton.isSelected ? "tray.fill" : "tray", count: inboxItems.count, tint: nil, tinted: inboxButton.isSelected || isInboxTargeted, bordered: isInboxTargeted)
        inboxButton.accessibilityLabel = "\(AppStrings.inbox), \(inboxItems.count)"
        emptyLabel.font = Theme.font(.footnote, compatibleWith: traitCollection)
        emptyLabel.text = AppStrings.localized(inboxButton.isSelected ? "timeline.tray.inbox.empty" : "timeline.tray.empty")
        emptyLabel.isHidden = !activeItems.isEmpty
        collectionView.reloadData()
    }

    private func applyCountButton(_ button: UIButton, symbol: String, count: Int, tint: UIColor?, tinted: Bool, bordered: Bool) {
        var config: UIButton.Configuration = tinted ? .tinted() : .plain()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = tint
        config.baseForegroundColor = tint
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        config.attributedTitle = AttributedString("\(count)", attributes: AttributeContainer([.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        config.background.strokeColor = bordered ? .tintColor : nil
        config.background.strokeWidth = bordered ? 1.5 : 0
        button.configuration = config
    }

    private func setDropHighlight(inboxButton: Bool, active: Bool) {
        if inboxButton {
            guard isInboxTargeted != active else { return }
            isInboxTargeted = active
            applyCountButton(self.inboxButton, symbol: self.inboxButton.isSelected ? "tray.fill" : "tray", count: inboxItems.count, tint: nil, tinted: self.inboxButton.isSelected || active, bordered: active)
        } else {
            guard isStripTargeted != active else { return }
            isStripTargeted = active
            let color = UIColor.tintColor.resolvedColor(with: traitCollection)
            collectionView.layer.borderWidth = active ? 1.5 : 0
            collectionView.layer.borderColor = active ? color.cgColor : nil
            collectionView.backgroundColor = active ? color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.18 : 0.10) : .clear
        }
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { activeItems.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell { cv.dequeueConfiguredReusableCell(using: itemReg, for: ip, item: activeItems[ip.item]) }
    func collectionView(_: UICollectionView, shouldHighlightItemAt ip: IndexPath) -> Bool { if case let .chip(c) = activeItems[ip.item] { c.isTappable } else { false } }

    func collectionView(_: UICollectionView, shouldSelectItemAt ip: IndexPath) -> Bool {
        if case let .chip(chip) = activeItems[ip.item], chip.isTappable { onSelectChip?(chip) }
        return false
    }

    func collectionView(_: UICollectionView, itemsForBeginning _: any UIDragSession, at ip: IndexPath) -> [UIDragItem] {
        guard case let .chip(chip) = activeItems[ip.item], let payload = chip.payload else { return [] }
        return [payload.makeDragItem(title: chip.title)]
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) { onDragEnd?() }

    func dropInteraction(_: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { TimelineDragPayload.from(session)?.draggedLineID != nil }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit _: any UIDropSession) { setDropHighlight(inboxButton: interaction.view === inboxButton, active: false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd _: any UIDropSession) { setDropHighlight(inboxButton: interaction.view === inboxButton, active: false) }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        let isInboxBtn = interaction.view === inboxButton
        let toInbox = isInboxBtn || inboxButton.isSelected
        let op: UIDropOperation = if let payload = TimelineDragPayload.from(session) {
            if toInbox { payload.canReturnToInbox ? .move : .forbidden }
            else if case .scheduledLine = payload.source { .move }
            else { .cancel }
        } else { .forbidden }
        setDropHighlight(inboxButton: isInboxBtn, active: op == .move)
        return UIDropProposal(operation: op)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        let isInboxBtn = interaction.view === inboxButton
        setDropHighlight(inboxButton: isInboxBtn, active: false)
        guard let payload = TimelineDragPayload.from(session) else { return }
        let toInbox = isInboxBtn || inboxButton.isSelected
        if toInbox ? payload.canReturnToInbox : (payload.draggedLineID != nil) { onDrop?(payload, toInbox) }
    }

    private final class TrayItemCell: UICollectionViewCell {
        override func preferredLayoutAttributesFitting(_ attrs: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
            let fitted = super.preferredLayoutAttributesFitting(attrs)
            fitted.size = CGSize(width: min(200, ceil(fitted.size.width)), height: Theme.minimumTarget)
            return fitted
        }

        func configure(_ item: StripItem, actions: [RowAction]) {
            isAccessibilityElement = true
            var content = UIListContentConfiguration.cell()
            content.axesPreservingSuperviewLayoutMargins = []
            content.imageToTextPadding = 5
            content.textProperties.numberOfLines = 1
            var bg = UIBackgroundConfiguration.clear()
            switch item {
            case let .label(text):
                content.directionalLayoutMargins = .init(top: 0, leading: 2, bottom: 0, trailing: 2)
                content.attributedText = NSAttributedString(string: text, attributes: [.font: Theme.font(.caption1, weight: .semibold, compatibleWith: traitCollection), .foregroundColor: UIColor.secondaryLabel])
                accessibilityIdentifier = nil
                accessibilityLabel = text
                accessibilityTraits = .header
                accessibilityCustomActions = nil
            case let .chip(chip):
                content.directionalLayoutMargins = .init(top: 0, leading: 10, bottom: 0, trailing: 10)
                content.image = UIImage(systemName: chip.symbolName, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium))
                content.imageProperties.tintColor = chip.isCompleted ? chip.tint.withAlphaComponent(0.5) : chip.tint
                var attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(.subheadline, weight: .medium, compatibleWith: traitCollection), .foregroundColor: chip.isCompleted ? UIColor.secondaryLabel : .label]
                if chip.isCompleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                content.attributedText = NSAttributedString(string: chip.title, attributes: attrs)
                bg.backgroundColor = .secondarySystemBackground
                bg.cornerRadius = 10
                bg.backgroundInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
                accessibilityIdentifier = chip.id
                accessibilityLabel = chip.title
                accessibilityTraits = chip.isTappable ? .button : .staticText
                accessibilityCustomActions = actions.accessibilityCustomActions
            }
            contentConfiguration = content
            backgroundConfiguration = bg
        }
    }
}
