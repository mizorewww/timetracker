import SnapKit
import UIKit

/// A page or form drawn as a list. Subclasses describe the list in
/// `makeSections()`; reading an `@Observable` value there refreshes the list
/// when it changes. Call `reload()` after changing local state.
class ListViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDragDelegate,
    UICollectionViewDropDelegate, UIGestureRecognizerDelegate
{
    private typealias DataSource = UICollectionViewDiffableDataSource<String, String>
    private typealias Snapshot = NSDiffableDataSourceSnapshot<String, String>

    private static let maximumContentWidth: CGFloat = 840

    let listAppearance: UICollectionLayoutListConfiguration.Appearance
    var showsSeparators: Bool { true }
    /// For pages that show the time or something that runs.
    private(set) lazy var clock = PageClock { [weak self] in self?.reload() }
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private lazy var dataSource = makeDataSource()
    private var sections: [String: ListSection] = [:]
    private var rows: [String: ListRow] = [:]
    /// Updates wait while a context menu is open or a row is dragged, so the
    /// row cannot move away.
    private var isHoldingUpdates = false
    private var activeDragPayload: Any?
    private(set) var isMultiSelecting = false
    private(set) var selectedEditingRowIDs: Set<String> = []

    /// Subclasses that allow multi-select return true and mark selectable rows
    /// with `ListRow.isSelectableInEditingMode`.
    var supportsMultiSelect: Bool { false }

    init(appearance: UICollectionLayoutListConfiguration.Appearance = .insetGrouped) {
        listAppearance = appearance
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func makeSections() -> [ListSection] {
        []
    }

    func reload() {
        setNeedsUpdateProperties()
    }

    /// Until the list has arrived there.
    private var isScrollingToTop = false

    private var isAtTop: Bool {
        collectionView.contentOffset.y < 1 - collectionView.adjustedContentInset.top
    }

    func scrollToTop() {
        // Without a way to go, no end would be reported.
        isScrollingToTop = isAtTop == false
        guard isScrollingToTop else { return }
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: true)
    }

    /// The large title unfolds on the way and moves the top.
    func scrollViewDidChangeAdjustedContentInset(_: UIScrollView) {
        if isScrollingToTop { scrollToTop() }
    }

    /// Also reported for an animation that the next one replaces.
    func scrollViewDidEndScrollingAnimation(_: UIScrollView) {
        if isAtTop { isScrollingToTop = false }
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        isScrollingToTop = false
    }

    /// For rows with both an order and a menu: a finger held still opens the
    /// menu, one that moves drags the row.
    var liftsRows = false {
        didSet {
            collectionView.dragInteractionEnabled = liftsRows
            collectionView.dragDelegate = liftsRows ? self : nil
            collectionView.dropDelegate = liftsRows ? self : nil
        }
    }

    /// Keeps the bar off the timer or the keyboard below it.
    private static let bottomBarSpacing: CGFloat = 8

    /// Floats above the safe area or the keyboard. The list scrolls below it.
    var bottomBar: UIView? {
        didSet {
            guard bottomBar !== oldValue, isViewLoaded else { return }
            oldValue?.removeInteraction(bottomBarEdge)
            oldValue?.removeFromSuperview()
            view.setNeedsLayout()
            showBottomBar()
        }
    }

    /// The page without the bar, for what else floats at the bottom.
    let areaAboveBottomBar = UILayoutGuide()

    /// Keeps the bar readable above the rows, the way the system's own bars are.
    private lazy var bottomBarEdge: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.scrollView = collectionView
        interaction.edge = .bottom
        return interaction
    }()

    private func showBottomBar() {
        if let bottomBar { view.addSubview(bottomBar) }
        areaAboveBottomBar.snp.remakeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(bottomBar?.snp.top ?? view.snp.bottom)
        }
        // Rows would show between the buttons of the bar.
        collectionView.bottomEdgeEffect.style = bottomBar == nil ? .automatic : .hard
        guard let bottomBar else { return }
        bottomBar.addInteraction(bottomBarEdge)
        // The undo message pulls towards the bottom and would flatten the bar.
        bottomBar.setContentCompressionResistancePriority(.required, for: .vertical)
        bottomBar.snp.makeConstraints { make in
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            make.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).offset(-Self.bottomBarSpacing)
            make.bottom.lessThanOrEqualTo(view.keyboardLayoutGuide.snp.top).offset(-Self.bottomBarSpacing)
            make.bottom.equalTo(view.safeAreaLayoutGuide).offset(-Self.bottomBarSpacing).priority(.high)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = bottomBar.map { $0.frame.height + Self.bottomBarSpacing } ?? 0
        guard collectionView.contentInset.bottom != height else { return }
        collectionView.contentInset.bottom = height
        collectionView.verticalScrollIndicatorInsets.bottom = height
    }

    /// Drags a row by touch.
    private let press = UILongPressGestureRecognizer()

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.keyboardDismissMode = .interactive
        // Arrow keys walk through the sidebar's pages; elsewhere a row acts, so
        // it waits for the space bar.
        collectionView.selectionFollowsFocus = listAppearance == .sidebar
        view.addSubview(collectionView)
        // The list ends above the keyboard, which makes UIKit scroll the edited
        // row into view.
        if listAppearance == .grouped || listAppearance == .insetGrouped { view.backgroundColor = Theme.background }
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        collectionView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }
        setContentScrollView(collectionView)
        press.addTarget(self, action: #selector(dragRow))
        // The mouse scrolls without dragging, so it moves a row at once.
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragRow))
        press.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { $0.rawValue as NSNumber }
        drag.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        for gesture in [press, drag] {
            gesture.delegate = self
            collectionView.addGestureRecognizer(gesture)
        }
        view.addLayoutGuide(areaAboveBottomBar)
        showBottomBar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMultiSelecting, isMovingFromParent || isBeingDismissed {
            setMultiSelecting(false, animated: false)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    // MARK: - Undo

    /// The page takes a shake or ⌘Z while no text has the caret. Without its own input view a menu would bring the keyboard up.
    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { noInputView }
    private let noInputView = UIView()

    // MARK: - Multi-Select (System Editing Mode)

    func setMultiSelecting(_ editing: Bool, initialRowID: String? = nil, animated: Bool = true) {
        guard editing != isMultiSelecting else {
            if editing, let initialRowID, rows[initialRowID]?.isSelectableInEditingMode == true {
                selectedEditingRowIDs.insert(initialRowID)
                didToggleEditingRow(initialRowID, isSelected: true)
                synchronizeEditingSelection()
            }
            return
        }
        willChangeMultiSelecting(editing)
        isMultiSelecting = editing
        if editing {
            selectedEditingRowIDs = []
            collectionView.isEditing = true
            if let initialRowID, rows[initialRowID]?.isSelectableInEditingMode == true {
                selectedEditingRowIDs.insert(initialRowID)
                didToggleEditingRow(initialRowID, isSelected: true)
            }
            synchronizeEditingSelection()
        } else {
            selectedEditingRowIDs = []
            for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: indexPath, animated: animated)
            }
            collectionView.isEditing = false
            bottomBar = nil
            synchronizeSelection()
        }
        didChangeMultiSelecting(editing)
        if editing {
            editingSelectionDidChange()
        }
    }

    func setEditingRowSelected(_ rowID: String, isSelected: Bool) {
        guard isMultiSelecting, rows[rowID]?.isSelectableInEditingMode == true else { return }
        if isSelected {
            selectedEditingRowIDs.insert(rowID)
            if let indexPath = dataSource.indexPath(for: rowID) {
                collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
            }
        } else {
            selectedEditingRowIDs.remove(rowID)
            if let indexPath = dataSource.indexPath(for: rowID) {
                collectionView.deselectItem(at: indexPath, animated: false)
            }
        }
    }

    func willChangeMultiSelecting(_: Bool) {}
    func didChangeMultiSelecting(_: Bool) {}
    func didToggleEditingRow(_: String, isSelected _: Bool) {}
    func editingSelectionDidChange() {}

    override func updateProperties() {
        super.updateProperties()
        apply(makeSections())
    }

    func scrollToRow(
        _ id: String,
        at position: UICollectionView.ScrollPosition = .centeredVertically,
        animated: Bool = true
    ) {
        guard let indexPath = dataSource.indexPath(for: id) else { return }
        collectionView.scrollToItem(at: indexPath, at: position, animated: animated && view.window != nil)
    }

    /// Brings a section to the top, header first, as far as there is content below.
    func scrollToSection(_ id: String) {
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        guard let index = dataSource.snapshot().indexOfSection(id),
              let header = collectionView.layoutAttributesForSupplementaryElement(
                  ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index)
              )
        else { return }
        let insets = collectionView.adjustedContentInset
        let visible = CGSize(width: 1, height: collectionView.bounds.height - insets.top - insets.bottom)
        collectionView.scrollRectToVisible(CGRect(origin: header.frame.origin, size: visible), animated: true)
    }

    /// Puts the caret into the text of a row that may just have been added.
    func beginEditing(row id: String) {
        reload()
        updatePropertiesIfNeeded()
        if cell(forRow: id) == nil {
            scrollToRow(id, animated: false)
            collectionView.layoutIfNeeded()
        }
        let cell = cell(forRow: id)
        if let item = cell?.firstDescendant(ChecklistRowView.self) {
            item.beginEditing()
        } else if let text = cell?.firstDescendant(FormTextView.self) {
            text.becomeFirstResponder()
        } else {
            cell?.firstDescendant(FormTextField.self)?.becomeFirstResponder()
        }
    }

    /// Whether the caret is in one of the rows.
    var isEditingText: Bool {
        collectionView.containsFirstResponder
    }

    func cell(forRow id: String) -> UICollectionViewCell? {
        dataSource.indexPath(for: id).flatMap(collectionView.cellForItem)
    }

    // MARK: - Updates

    private func apply(_ newSections: [ListSection]) {
        guard isHoldingUpdates == false else { return }
        let oldRows = rows
        let newRows = Dictionary(uniqueKeysWithValues: newSections.flatMap(\.rows).map { ($0.id, $0) })

        var snapshot = Snapshot()
        for section in newSections {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.rows.map(\.id), toSection: section.id)
        }
        let structureChanged = Self.structure(snapshot) != Self.structure(dataSource.snapshot())
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { id in
            guard let old = oldRows[id], let new = newRows[id] else { return false }
            return new.content == nil || new.content != old.content || new.isStale != old.isStale
                || new.isExpanded != old.isExpanded
                || new.isSelectableInEditingMode != old.isSelectableInEditingMode
        })
        // Rows without a `content` value refresh every time, so they say
        // nothing about whether the list looks different.
        let contentChanged = snapshot.reconfiguredItemIdentifiers.contains { newRows[$0]?.content != nil }
        let selectionChanged = newRows.values.contains { $0.isSelected != (oldRows[$0.id]?.isSelected ?? false) }
        let textsChanged = newSections.contains {
            $0.header != sections[$0.id]?.header || $0.footer != sections[$0.id]?.footer
        }
        let animates = UIView.areAnimationsEnabled && oldRows.isEmpty == false && view.window != nil
            && (structureChanged || contentChanged || selectionChanged || textsChanged)
        let update = { [self] in
            sections = Dictionary(uniqueKeysWithValues: newSections.map { ($0.id, $0) })
            rows = newRows
            dataSource.apply(snapshot, animatingDifferences: animates && UIAccessibility.isReduceMotionEnabled == false)
            refreshVisibleSupplements()
            synchronizeSelection()
        }
        if animates { Motion.animate(collectionView, update) } else { update() }
    }

    private static func structure(_ snapshot: Snapshot) -> [[String]] {
        snapshot.sectionIdentifiers.map { [$0] + snapshot.itemIdentifiers(inSection: $0) }
    }

    private func refreshVisibleSupplements() {
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let cell = collectionView.supplementaryView(forElementKind: kind, at: indexPath)
                    as? UICollectionViewListCell else { continue }
                configureSupplement(cell, kind: kind, at: indexPath)
            }
        }
    }

    private func synchronizeSelection() {
        guard collectionView.isEditing == false else {
            synchronizeEditingSelection()
            return
        }
        let selected = Set(rows.values.filter(\.isSelected).compactMap { dataSource.indexPath(for: $0.id) })
        let current = Set(collectionView.indexPathsForSelectedItems ?? [])
        collectionView.allowsMultipleSelection = selected.count > 1
        for indexPath in current.subtracting(selected) {
            collectionView.deselectItem(at: indexPath, animated: true)
        }
        for indexPath in selected.subtracting(current) {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    private func synchronizeEditingSelection() {
        selectedEditingRowIDs = selectedEditingRowIDs.filter { rows[$0]?.isSelectableInEditingMode == true }
        let desiredPaths = Set(selectedEditingRowIDs.compactMap { dataSource.indexPath(for: $0) })
        let currentPaths = Set(collectionView.indexPathsForSelectedItems ?? [])
        for indexPath in currentPaths.subtracting(desiredPaths) {
            collectionView.deselectItem(at: indexPath, animated: false)
        }
        for indexPath in desiredPaths.subtracting(currentPaths) {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
        editingSelectionDidChange()
    }

    // MARK: - Layout and cells

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            guard let self else { return nil }
            let sectionModel = dataSource.sectionIdentifier(for: index).flatMap { self.sections[$0] }
            let appearance = sectionModel?.appearance ?? listAppearance
            var configuration = UICollectionLayoutListConfiguration(appearance: appearance)
            // The page draws it, or what the page is presented in.
            configuration.backgroundColor = .clear
            configuration.showsSeparators = showsSeparators && sectionModel?.appearance != .plain
            if let sectionModel {
                let hasHeader = sectionModel.header != nil || sectionModel.headerConfiguration != nil
                configuration.headerMode = hasHeader ? .supplementary : .none
                configuration.footerMode = sectionModel.footer == nil ? .none : .supplementary
            }
            configuration.leadingSwipeActionsConfigurationProvider = { [weak self] in
                self?.collectionView.isEditing == true ? nil : self?.swipeActions(at: $0, side: \.leadingSwipe)
            }
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] in
                self?.collectionView.isEditing == true ? nil : self?.swipeActions(at: $0, side: \.trailingSwipe)
            }
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            if listAppearance == .insetGrouped {
                // The list's own insets can stay at an old value when the page
                // gets another width.
                let covered = environment.container.effectiveContentInsets
                let margins = systemMinimumLayoutMargins
                let width = environment.container.contentSize.width
                    - covered.leading - margins.leading - covered.trailing - margins.trailing
                // A label and its value stay close together in a wide window.
                let spare = max(0, width - Self.maximumContentWidth) / 2
                if appearance == .insetGrouped {
                    section.contentInsets.leading = covered.leading + margins.leading + spare
                    section.contentInsets.trailing = covered.trailing + margins.trailing + spare
                } else if appearance == .plain {
                    // Text to write in, with room to tap below its last line.
                    section.contentInsets.top = sectionModel?.verticalInsets?.top ?? 20
                    section.contentInsets.bottom = sectionModel?.verticalInsets?.bottom ?? 96
                    section.contentInsets.leading = covered.leading + spare
                    section.contentInsets.trailing = covered.trailing + spare
                }
            }
            return section
        }
    }

    private func makeDataSource() -> DataSource {
        let cell = UICollectionView.CellRegistration<RowCell, String> { [weak self] cell, _, id in
            self?.configure(cell, rowID: id)
        }
        let header = makeSupplementRegistration(UICollectionView.elementKindSectionHeader)
        let footer = makeSupplementRegistration(UICollectionView.elementKindSectionFooter)
        let source = DataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: id)
        }
        source.supplementaryViewProvider = { collectionView, kind, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(
                using: kind == UICollectionView.elementKindSectionHeader ? header : footer,
                for: indexPath
            )
        }
        source.reorderingHandlers.canReorderItem = { [weak self] in self?.canReorder($0) ?? false }
        source.reorderingHandlers.didReorder = { [weak self] transaction in
            for change in transaction.sectionTransactions where change.difference.isEmpty == false {
                UISelectionFeedbackGenerator().selectionChanged()
                self?.sections[change.sectionIdentifier]?.onReorder?(change.finalSnapshot.items)
            }
        }
        return source
    }

    private func makeSupplementRegistration(
        _ kind: String
    ) -> UICollectionView.SupplementaryRegistration<UICollectionViewListCell> {
        UICollectionView.SupplementaryRegistration(elementKind: kind) { [weak self] cell, kind, indexPath in
            self?.configureSupplement(cell, kind: kind, at: indexPath)
        }
    }

    private func section(ofRow id: String) -> ListSection? {
        dataSource.snapshot().sectionIdentifier(containingItem: id).flatMap { sections[$0] }
    }

    private func configure(_ cell: RowCell, rowID: String) {
        guard let row = rows[rowID] else { return }
        // The cell keeps its own views: taking one out and back in would make
        // it slide in again, and close an open menu.
        var accessories = row.accessories
        if let icon = row.icon {
            cell.icon.configure(
                symbol: icon.symbol,
                tint: icon.tint,
                animated: cell.shownRowID == rowID
            )
            cell.icon.frame.size = cell.icon.intrinsicContentSize
            accessories.insert(
                .customView(configuration: .init(customView: cell.icon, placement: .leading())),
                at: 0
            )
        }
        if row.isSelectableInEditingMode {
            accessories.insert(.multiselect(displayed: .whenEditing), at: 0)
        }
        if let isExpanded = row.isExpanded {
            cell.chevron.setExpanded(isExpanded, animated: cell.shownRowID == rowID)
            accessories.append(.customView(configuration: .init(customView: cell.chevron, placement: .trailing())))
        }
        if row.showsMenuButton {
            cell.menuButton.menu = RowAction.menu(row.menu)
            accessories.append(.customView(configuration: .init(
                customView: cell.menuButton, placement: .trailing(), reservedLayoutWidth: .custom(28)
            )))
        }
        cell.accessories = accessories
        cell.indentationLevel = row.indentationLevel
        cell.accessibilityIdentifier = row.identifier
        cell.accessibilityHint = row.accessibilityHint
        cell.accessibilityExpandedStatusBlock = { [weak self] in
            self?.rows[rowID]?.isExpanded.map { $0 ? .expanded : .collapsed } ?? .unsupported
        }
        if row.onSelect == nil {
            cell.accessibilityTraits.remove(.button)
        } else {
            cell.accessibilityTraits.insert(.button)
        }
        // The list adds the swipe actions.
        cell.accessibilityCustomActions = row.accessibilityCustomActions + reorderingActions(rowID: rowID)
        cell.automaticallyUpdatesBackgroundConfiguration = false
        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let cell = cell as? RowCell, let row = self?.rows[rowID] else { return }
            let update = {
                // The system fills a selected row and one with the keyboard
                // focus with the accent color, which would hide the row's own
                // colors. The focus has a ring.
                var state = state
                state.isFocused = false
                cell.contentConfiguration = row.configuration(state)
                cell.alignSeparator()
                var background: UIBackgroundConfiguration
                if let custom = row.background?(state) {
                    background = custom
                } else {
                    let rowSection = self?.section(ofRow: rowID)
                    if (rowSection?.appearance ?? self?.listAppearance) == .plain {
                        background = .clear()
                    } else {
                        background = cell.defaultBackgroundConfiguration().updated(for: state)
                    }
                    if let color = rowSection?.backgroundColor {
                        background.backgroundColor = color
                    }
                }
                if state.isSelected { background.backgroundColor = .quaternarySystemFill }
                cell.backgroundConfiguration = background
                cell.contentView.alpha = row.isStale ? 0.35 : 1
                cell.contentView.isUserInteractionEnabled = state.isEditing == false
                if state.isEditing, row.isSelectableInEditingMode {
                    cell.isAccessibilityElement = true
                    cell.accessibilityLabel = row.editingAccessibilityLabel
                    cell.accessibilityTraits = state.isSelected ? [.button, .selected] : [.button]
                    cell.accessibilityCustomActions = []
                } else {
                    cell.isAccessibilityElement = false
                    cell.accessibilityLabel = nil
                    cell.accessibilityTraits.remove(.selected)
                    if row.onSelect == nil {
                        cell.accessibilityTraits.remove(.button)
                    } else {
                        cell.accessibilityTraits.insert(.button)
                    }
                    cell.accessibilityCustomActions = row.accessibilityCustomActions
                        + (self?.reorderingActions(rowID: rowID) ?? [])
                }
            }
            // A reused cell takes on its new row at once; only the same row
            // moves from old content to new.
            if cell.shownRowID == rowID { update() } else { UIView.performWithoutAnimation(update) }
            cell.shownRowID = rowID
        }
        cell.accessibilityElementsHidden = row.isStale
        cell.isUserInteractionEnabled = row.isStale == false
        cell.setNeedsUpdateConfiguration()
    }

    private func configureSupplement(_ cell: UICollectionViewListCell, kind: String, at indexPath: IndexPath) {
        guard let id = dataSource.sectionIdentifier(for: indexPath.section), let section = sections[id] else { return }
        if kind == UICollectionView.elementKindSectionHeader {
            if let configuration = section.headerConfiguration {
                cell.contentConfiguration = configuration
                return
            }
            var configuration = UIListContentConfiguration.header()
            configuration.text = section.header
            cell.contentConfiguration = configuration
            cell.accessibilityTraits = .header
        } else {
            var configuration = UIListContentConfiguration.footer()
            configuration.text = section.footer
            // Apart from the next section's header.
            configuration.directionalLayoutMargins.bottom += 12
            cell.contentConfiguration = configuration
        }
    }

    private func swipeActions(
        at indexPath: IndexPath,
        side: KeyPath<ListRow, [RowAction]>
    ) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let actions = rows[id]?[keyPath: side].filter(\.isEnabled),
              let first = actions.first
        else { return nil }
        let configuration = UISwipeActionsConfiguration(actions: actions.map { action in
            let contextual = UIContextualAction(
                style: action.isDestructive ? .destructive : .normal,
                title: action.swipeTitle ?? action.title
            ) { _, _, done in
                action.handler()
                // The row leaves through the next snapshot, not the swipe.
                done(false)
            }
            contextual.image = action.symbol.flatMap { UIImage(systemName: $0) }
            if let tint = action.tint { contextual.backgroundColor = tint }
            return contextual
        })
        // The start side is where the system's back swipe begins.
        configuration.performsFirstActionWithFullSwipe = side == \.trailingSwipe && first.allowsFullSwipe && first.isDestructive == false
        return configuration
    }

    // MARK: - Dragging rows

    /// A long press drags a row, like the reorder control some rows show.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard liftsRows == false,
              collectionView.isEditing == false,
              let indexPath = collectionView.indexPathForItem(at: gesture.location(in: collectionView))
        else { return false }
        return canDrag(at: indexPath)
    }

    private func isEditingCell(at indexPath: IndexPath) -> Bool {
        collectionView.cellForItem(at: indexPath)?.containsFirstResponder == true
    }

    /// In a row that is being edited, dragging selects text.
    private func canDrag(at indexPath: IndexPath) -> Bool {
        collectionView.isEditing == false
            && dataSource.itemIdentifier(for: indexPath).map(canReorder) == true
            && isEditingCell(at: indexPath) == false
    }

    /// Returns a drag payload if the row at `indexPath` can be dragged.
    /// By default, rows in sections with `onReorder` drag within their section.
    func dragPayload(at indexPath: IndexPath, inSection sectionID: String) -> Any? {
        canDrag(at: indexPath) ? sectionID : nil
    }

    /// Decides whether `payload` may drop at `destination` and optionally what
    /// to run when it lands. Returning `nil` rejects the drop. A `nil` `perform`
    /// lets the diffable data source handle same-section reordering.
    func dropAction(
        for payload: Any,
        at _: IndexPath,
        inSection sectionID: String
    ) -> (intent: UICollectionViewDropProposal.Intent, perform: (() -> Void)?)? {
        guard let source = payload as? String, sectionID == source else { return nil }
        return (.insertAtDestinationIndexPath, nil)
    }

    func collectionView(
        _: UICollectionView, itemsForBeginning _: any UIDragSession, at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard collectionView.isEditing == false,
              let sectionID = dataSource.sectionIdentifier(for: indexPath.section),
              let payload = dragPayload(at: indexPath, inSection: sectionID)
        else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = payload
        return [item]
    }

    func collectionView(_: UICollectionView, dragSessionIsRestrictedToDraggingApplication _: any UIDragSession) -> Bool {
        true
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin session: any UIDragSession) {
        activeDragPayload = session.items.first?.localObject
        isHoldingUpdates = true
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) {
        activeDragPayload = nil
        isHoldingUpdates = false
        reload()
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(
        _: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard let payload = session.localDragSession?.items.first?.localObject ?? activeDragPayload,
              let destination,
              let sectionID = dataSource.sectionIdentifier(for: destination.section),
              let action = dropAction(for: payload, at: destination, inSection: sectionID)
        else { return UICollectionViewDropProposal(operation: .cancel) }
        return UICollectionViewDropProposal(operation: .move, intent: action.intent)
    }

    /// The data source moves the row and reports it as `didReorder` when
    /// `dropAction` leaves `perform` nil.
    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let payload = coordinator.items.first?.dragItem.localObject ?? activeDragPayload,
              let destination = coordinator.destinationIndexPath,
              let sectionID = dataSource.sectionIdentifier(for: destination.section)
        else { return }
        dropAction(for: payload, at: destination, inSection: sectionID)?.perform?()
    }

    @objc private func dragRow(_ gesture: UIGestureRecognizer) {
        let location = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let indexPath = collectionView.indexPathForItem(at: location),
                  collectionView.beginInteractiveMovementForItem(at: indexPath) else { return }
            isHoldingUpdates = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            collectionView.updateInteractiveMovementTargetPosition(
                CGPoint(x: collectionView.bounds.midX, y: location.y)
            )
        case .ended:
            isHoldingUpdates = false
            collectionView.endInteractiveMovement()
            // Catches up with what changed meanwhile, or undoes a refused move.
            reload()
        default:
            isHoldingUpdates = false
            collectionView.cancelInteractiveMovement()
            reload()
        }
    }

    /// Dragging for VoiceOver.
    private func reorderingActions(rowID: String) -> [UIAccessibilityCustomAction] {
        guard canReorder(rowID) else { return [] }
        return [("list.moveUp", -1), ("list.moveDown", 1)].map { key, offset in
            UIAccessibilityCustomAction(name: AppStrings.localized(key)) { [weak self] _ in
                self?.move(rowID, by: offset) ?? false
            }
        }
    }

    private func move(_ id: String, by offset: Int) -> Bool {
        guard let section = section(ofRow: id), let onReorder = section.onReorder else { return false }
        var ids = section.rows.map(\.id).filter(canReorder)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return false }
        ids.swapAt(index, index + offset)
        onReorder(ids)
        return true
    }

    private func canReorder(_ id: String) -> Bool {
        collectionView.isEditing == false
            && rows[id]?.isReorderable == true
            && section(ofRow: id)?.onReorder != nil
    }

    // MARK: - UICollectionViewDelegate

    /// A dragged row stays among the reorderable rows of its section.
    func collectionView(
        _: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
        atCurrentIndexPath _: IndexPath,
        toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
        guard let sectionID = dataSource.sectionIdentifier(for: original.section), let section = sections[sectionID],
              let first = section.rows.firstIndex(where: \.isReorderable),
              let last = section.rows.lastIndex(where: \.isReorderable)
        else { return original }
        let item = proposed.section == original.section
            ? min(max(proposed.item, first), last)
            : proposed.section < original.section ? first : last
        return IndexPath(item: item, section: original.section)
    }

    /// The page on screen is not chosen again when the focus enters the sidebar:
    /// that would lead back to its start.
    func collectionView(
        _ collectionView: UICollectionView, selectionFollowsFocusForItemAt indexPath: IndexPath
    ) -> Bool {
        guard collectionView.selectionFollowsFocus, let row = row(at: indexPath) else { return false }
        return row.actsOnFocus && row.isSelected == false
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        if collectionView.isEditing {
            return row(at: indexPath)?.isSelectableInEditingMode == true
        }
        return row(at: indexPath)?.onSelect != nil
    }

    /// Taps only run the row's action; the highlight follows `isSelected`.
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        if collectionView.isEditing {
            return row(at: indexPath)?.isSelectableInEditingMode == true
        }
        row(at: indexPath)?.onSelect?()
        return false
    }

    func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        if collectionView.isEditing {
            return true
        }
        row(at: indexPath)?.onSelect?()
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard collectionView.isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        selectedEditingRowIDs.insert(id)
        didToggleEditingRow(id, isSelected: true)
        editingSelectionDidChange()
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard collectionView.isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        selectedEditingRowIDs.remove(id)
        didToggleEditingRow(id, isSelected: false)
        editingSelectionDidChange()
    }

    func collectionView(
        _: UICollectionView,
        shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) -> Bool {
        supportsMultiSelect && row(at: indexPath)?.isSelectableInEditingMode == true
    }

    func collectionView(
        _: UICollectionView,
        didBeginMultipleSelectionInteractionAt _: IndexPath
    ) {
        if isMultiSelecting == false {
            setMultiSelecting(true, animated: true)
        }
    }

    private func row(at indexPath: IndexPath) -> ListRow? {
        dataSource.itemIdentifier(for: indexPath).flatMap { rows[$0] }
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard collectionView.isEditing == false,
              let indexPath = indexPaths.first,
              isEditingCell(at: indexPath) == false,
              let id = dataSource.itemIdentifier(for: indexPath),
              let row = rows[id]
        else { return nil }
        let isTouch = collectionView.panGestureRecognizer.numberOfTouches > 0 || press.numberOfTouches > 0
        let actions = liftsRows && isTouch ? row.menu : row.contextMenu
        guard actions.isEmpty == false,
              // A finger held on such a row drags it.
              liftsRows || canReorder(id) == false || press.numberOfTouches == 0
        else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let row = self?.rows[id] else { return nil }
            return RowAction.menu(self?.liftsRows == true && isTouch ? row.menu : row.contextMenu)
        }
    }

    func collectionView(
        _: UICollectionView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?
    ) {
        isHoldingUpdates = true
    }

    func collectionView(
        _: UICollectionView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let resume = { [weak self] in
            self?.isHoldingUpdates = false
            self?.reload()
        }
        if let animator { animator.addCompletion(resume) } else { resume() }
    }
}

/// Takes touches up to the edges of its row, where a thumb lands.
private final class RowMenuButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let superview else { return super.point(inside: point, with: event) }
        let place = convert(point, to: superview)
        let isBeyondStart = effectiveUserInterfaceLayoutDirection == .rightToLeft ? place.x <= frame.maxX : place.x >= frame.minX
        return superview.bounds.contains(place) && isBeyondStart
    }
}

private final class RowCell: UICollectionViewListCell {
    let icon = IconView()

    private(set) lazy var menuButton: UIButton = {
        let button = RowMenuButton(configuration: .plain())
        button.configuration?.image = UIImage(systemName: "ellipsis")
        // The list sizes an accessory by its content.
        button.configuration?.contentInsets.top = 12
        button.configuration?.contentInsets.bottom = 12
        button.configuration?.baseForegroundColor = .secondaryLabel
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = AppStrings.localized("common.more")
        button.toolTip = button.accessibilityLabel
        button.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        button.frame.size = CGSize(width: Theme.minimumTarget, height: Theme.minimumTarget)
        return button
    }()

    private(set) lazy var chevron = DisclosureChevronView()

    var shownRowID: String?
    private var separatorLeading: NSLayoutConstraint?

    /// A ring that keeps clear of the round corners of a card.
    override func layoutSubviews() {
        super.layoutSubviews()
        focusEffect = UIFocusHaloEffect(roundedRect: bounds.insetBy(dx: 4, dy: 4), cornerRadius: 12, curve: .circular)
    }

    /// Every separator starts at the same place, whatever its row holds. Left to
    /// the system, it runs out of the card after an update.
    func alignSeparator() {
        separatorLeading?.isActive = false
        separatorLeading = separatorLayoutGuide.leadingAnchor
            .constraint(equalTo: layoutMarginsGuide.leadingAnchor)
        separatorLeading?.isActive = true
    }
}
