import SnapKit
import UIKit

/// A page or form drawn as a list. Subclasses describe the list in
/// `makeSections()`; reading an `@Observable` value there refreshes the list
/// when it changes. Call `reload()` after changing local state.
class ListViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDragDelegate,
    UICollectionViewDropDelegate
{
    private typealias DataSource = UICollectionViewDiffableDataSource<String, String>
    private typealias Snapshot = NSDiffableDataSourceSnapshot<String, String>

    private static let maximumContentWidth: CGFloat = 840

    let listAppearance: UICollectionLayoutListConfiguration.Appearance
    var showsSeparators: Bool { true }
    /// Off where the system's back swipe begins on the same side.
    var allowsFullLeadingSwipe: Bool { false }
    /// For pages that show the time or something that runs.
    private(set) lazy var clock = PageClock { [weak self] in self?.reload() }
    private(set) lazy var collectionView: UICollectionView = ListCollectionView(
        frame: .zero,
        collectionViewLayout: makeLayout()
    )
    private lazy var dataSource = makeDataSource()
    private var sections: [String: ListSection] = [:]
    private var rows: [String: ListRow] = [:]
    /// Updates wait while a context menu is open or a row is dragged, so the
    /// row cannot move away.
    private var isHoldingUpdates = false
    private(set) var isMultiSelecting = false
    /// The row the latest `onReorder` is about, and how far sideways the finger went with it.
    private(set) var movedRowID: String?
    private(set) var movedSideways: CGFloat = 0
    private var drag: (rowID: String, start: CGPoint)?
    /// Marked while the finger is down.
    private var dropParentRowID: String? {
        didSet {
            guard dropParentRowID != oldValue else { return }
            for id in [oldValue, dropParentRowID] { id.flatMap(cell(forRow:))?.setNeedsUpdateConfiguration() }
        }
    }

    private(set) var selectedEditingRowIDs: Set<String> = []

    /// Subclasses that allow multi-select return true and mark selectable rows
    /// with `ListRow.isSelectableInEditingMode`.
    var supportsMultiSelect: Bool { false }
    private(set) lazy var selectItem = UIBarButtonItem(
        title: AppStrings.localized("tasks.action.select"),
        primaryAction: UIAction { [weak self] _ in self?.setMultiSelecting(true) }
    )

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

    /// Fills the page when nothing can be listed; nil shows the list.
    func showEmptyState(_ configuration: UIContentUnavailableConfiguration?) {
        var configuration = configuration
        // A list without sections has no color of its own.
        configuration?.background.backgroundColor = view.backgroundColor
        if let configuration, let shown = collectionView.backgroundView as? UIContentUnavailableView {
            shown.configuration = configuration
        } else if configuration != nil || collectionView.backgroundView != nil {
            Motion.crossfade(collectionView) {
                self.collectionView.backgroundView = configuration.map { UIContentUnavailableView(configuration: $0) }
            }
        }
    }

    /// Keeps the bar readable above the rows, the way the system's own bars are.
    private lazy var bottomBarEdge: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.scrollView = collectionView
        interaction.edge = .bottom
        return interaction
    }()

    private func showBottomBar() {
        guard let bottomBar else { return }
        view.addSubview(bottomBar)
        bottomBar.addInteraction(bottomBarEdge)
        bottomBar.snp.makeConstraints { make in
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide)
            make.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).offset(-Self.bottomBarSpacing)
            // A finger that misses the bar would type a suggestion.
            make.bottom.lessThanOrEqualTo(view.keyboardLayoutGuide.snp.top).offset(-2 * Self.bottomBarSpacing)
            make.bottom.equalTo(view.safeAreaLayoutGuide).offset(-Self.bottomBarSpacing).priority(.high)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = bottomBar.map { collectionView.frame.maxY - collectionView.safeAreaInsets.bottom - $0.frame.minY } ?? 0
        guard collectionView.contentInset.bottom != height else { return }
        collectionView.contentInset.bottom = height
        collectionView.verticalScrollIndicatorInsets.bottom = height
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.keyboardDismissMode = .interactive
        // Rows would show through the bars at the bottom, and between their buttons.
        collectionView.bottomEdgeEffect.style = .hard
        // Arrow keys walk through the sidebar's pages; elsewhere a row acts, so
        // it waits for the space bar.
        collectionView.selectionFollowsFocus = listAppearance == .sidebar
        view.addSubview(collectionView)
        // The list ends above the keyboard, which makes UIKit scroll the edited
        // row into view.
        if listAppearance == .grouped || listAppearance == .insetGrouped {
            view.backgroundColor = Theme.background
            collectionView.backgroundColor = Theme.background
        }
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        collectionView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }
        setContentScrollView(collectionView)
        showBottomBar()
        NotificationCenter.default.addObserver(self, selector: #selector(saveTyping), name: UIApplication.willResignActiveNotification, object: nil)
    }

    // MARK: - Typing

    var pendingSave: Task<Void, Never>?

    /// Saves what is being typed and leaves the caret where it is: the app may not come back to end the typing.
    @objc func saveTyping() {}

    /// Once the typing pauses.
    func saveTypingSoon() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.saveTyping() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        // A navigation controller would give the caret back to the same view when the page returns,
        // whatever its row shows by then.
        view.endEditing(true)
        super.viewWillDisappear(animated)
        if isMultiSelecting, isMovingFromParent || isBeingDismissed {
            setMultiSelecting(false, animated: false)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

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
        // The actions take the place of the tabs, as in Mail.
        tabBarController?.setTabBarHidden(editing, animated: animated)
        navigationController?.setToolbarHidden(editing == false, animated: animated)
        splitViewController?.setNeedsUpdateProperties()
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

    /// Scrolls no further than until a row that may just have been added is clear of the bars and the keyboard.
    func revealRow(_ id: String) {
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        func frame() -> CGRect? { dataSource.indexPath(for: id).flatMap(collectionView.layoutAttributesForItem)?.frame }
        guard let guess = frame() else { return }
        // It has its height only once it has been on the screen.
        let offset = collectionView.contentOffset
        collectionView.scrollRectToVisible(guess, animated: false)
        collectionView.layoutIfNeeded()
        let measured = frame() ?? guess
        collectionView.contentOffset = offset
        collectionView.scrollRectToVisible(measured, animated: true)
    }

    /// Brings a section to the top, header first, as far as there is content below.
    func scrollToSection(_ id: String) {
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        guard let index = index(ofSection: id),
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

    func cell(forRow id: String) -> UICollectionViewCell? {
        dataSource.indexPath(for: id).flatMap(collectionView.cellForItem)
    }

    /// Which row a cell shows now, or which section a header or a footer belongs to.
    func contentID(of view: UICollectionReusableView) -> String? {
        if let cell = view as? UICollectionViewCell, let path = collectionView.indexPath(for: cell) {
            return dataSource.itemIdentifier(for: path)
        }
        let kinds = [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter]
        for kind in kinds {
            let path = collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind).first {
                collectionView.supplementaryView(forElementKind: kind, at: $0) === view
            }
            if let id = path.flatMap({ dataSource.sectionIdentifier(for: $0.section) }) { return kind + id }
        }
        return nil
    }

    func index(ofSection id: String) -> Int? {
        dataSource.snapshot().indexOfSection(id)
    }

    // MARK: - Updates

    private func apply(_ newSections: [ListSection]) {
        guard isHoldingUpdates == false else { return }
        let newSections = newSections.flatMap(\.cards)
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
                    if let top = sectionModel?.verticalInsets?.top { section.contentInsets.top = top }
                    if let bottom = sectionModel?.verticalInsets?.bottom { section.contentInsets.bottom = bottom }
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
        if let title = row.menuButtonTitle {
            cell.menuButton.menu = RowAction.menu(row.menu, title: row.menuTitle)
            cell.menuButton.accessibilityLabel = "\(AppStrings.localized("common.more")), \(title)"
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
                if state.isSelected || self?.dropParentRowID == rowID { background.backgroundColor = .quaternarySystemFill }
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
        configuration.performsFirstActionWithFullSwipe = (side == \.trailingSwipe || allowsFullLeadingSwipe)
            && first.allowsFullSwipe && first.isDestructive == false
        return configuration
    }

    // MARK: - Dragging rows

    private func isEditingCell(at indexPath: IndexPath) -> Bool {
        collectionView.cellForItem(at: indexPath)?.containsFirstResponder == true
    }

    /// In a row that is being edited, dragging selects text.
    private func canDrag(at indexPath: IndexPath) -> Bool {
        collectionView.isEditing == false
            && dataSource.itemIdentifier(for: indexPath).map(canReorder) == true
            && isEditingCell(at: indexPath) == false
    }

    /// A drag would take the tap from a button that is held a little longer. The small symbols of a
    /// row give way to it, as in Reminders, but not a button that stands there to be pressed.
    private func isOnTitledButton(_ point: CGPoint) -> Bool {
        let hit = sequence(first: collectionView.hitTest(point, with: nil), next: { $0?.superview })
        return hit.lazy.compactMap { $0 as? UIButton }.first?.configuration?.title != nil
    }

    /// Rows stay in their section, or in one of the same group.
    private func canMoveRows(from source: String, to destination: String) -> Bool {
        source == destination
            ? sections[source]?.onReorder != nil
            : sections[source]?.reorderGroup.map { $0 == destination || $0 == sections[destination]?.reorderGroup } == true
    }

    func collectionView(
        _: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath
    ) -> [UIDragItem] {
        let start = session.location(in: collectionView)
        guard canDrag(at: indexPath), isOnTitledButton(start) == false, let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        drag = (id, start)
        session.localContext = self
        return [rows[id]?.dragItem?() ?? UIDragItem(itemProvider: NSItemProvider())]
    }

    func collectionView(_: UICollectionView, dragSessionIsRestrictedToDraggingApplication _: any UIDragSession) -> Bool {
        true
    }

    func collectionView(_: UICollectionView, dragSessionWillBegin _: any UIDragSession) {
        isHoldingUpdates = true
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) {
        dropParentRowID = nil
        isHoldingUpdates = false
        reload()
    }

    /// The row that the dragged one would become a child of, for lists with levels.
    func dropParent(ofRow _: String, in _: [String], sideways _: CGFloat) -> String? { nil }

    private func sideways(_ session: any UIDropSession) -> CGFloat {
        drag.map { session.location(in: collectionView).x - $0.start.x } ?? 0
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(
        _: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard let source = draggedSection(in: session), let target = dropSection(of: session, at: destination)
        else {
            dropParentRowID = nil
            return UICollectionViewDropProposal(operation: .cancel)
        }
        dropParentRowID = drag.flatMap { drag in
            guard target == source else { return nil }
            var rowIDs = dataSource.snapshot().itemIdentifiers(inSection: target).filter { $0 != drag.rowID }
            rowIDs.insert(drag.rowID, at: gap(among: rowIDs, session: session))
            return dropParent(ofRow: drag.rowID, in: rowIDs, sideways: sideways(session))
        }
        let isInside = destination?.section == index(ofSection: target)
        return UICollectionViewDropProposal(operation: .move, intent: isInside ? .insertAtDestinationIndexPath : .unspecified)
    }

    private func draggedSection(in session: any UIDropSession) -> String? {
        guard session.localDragSession?.localContext as? ListViewController === self else { return nil }
        return (drag?.rowID).flatMap { dataSource.snapshot().sectionIdentifier(containingItem: $0) }
    }

    /// The section that takes the dragged row. Where none does it stays in its own, as the first or the last
    /// one when the finger is above or below the rows.
    private func dropSection(of session: any UIDropSession, at destination: IndexPath?) -> String? {
        guard let source = draggedSection(in: session) else { return nil }
        if let target = destination.flatMap({ dataSource.sectionIdentifier(for: $0.section) }), canMoveRows(from: source, to: target) {
            return target
        }
        if canMoveRows(from: source, to: source) { return source }
        // Below the rows of the one section that takes it.
        guard let target = sections[source]?.reorderGroup, let section = index(ofSection: target),
              let first = collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: section)),
              session.location(in: collectionView).y > first.frame.minY
        else { return nil }
        return target
    }

    /// Where the gap for the dragged row is, among the others. The system tells
    /// only the row under the finger, which may be the one on either side of it.
    private func gap(among rowIDs: [String], session: any UIDropSession) -> Int {
        let y = session.location(in: collectionView).y
        let shown = collectionView.visibleCells.compactMap { cell in
            (cell as? RowCell)?.shownRowID.flatMap(rowIDs.firstIndex).map { (index: $0, isAbove: cell.frame.midY <= y) }
        }
        if let gap = shown.filter(\.isAbove).map(\.index).max().map({ $0 + 1 }) ?? shown.map(\.index).min() { return gap }
        // All of them are scrolled away.
        let last = rowIDs.last.flatMap(dataSource.indexPath).flatMap(collectionView.layoutAttributesForItem)
        return last.map { $0.frame.midY <= y } == true ? rowIDs.count : 0
    }

    /// Left to the data source, a row dropped on the edge of a section landed
    /// above the section's title row, wherever the gap was shown.
    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first, let source = item.sourceIndexPath,
              let id = dataSource.itemIdentifier(for: source),
              let sectionID = dropSection(of: coordinator.session, at: coordinator.destinationIndexPath),
              let section = index(ofSection: sectionID)
        else { return }
        var snapshot = dataSource.snapshot()
        let others = snapshot.itemIdentifiers(inSection: sectionID).filter { $0 != id }
        let target = destination(
            ofRowAt: source,
            proposed: IndexPath(item: gap(among: others, session: coordinator.session), section: section)
        )
        if target != source {
            if others.indices.contains(target.item) {
                snapshot.moveItem(id, beforeItem: others[target.item])
            } else if let last = others.last {
                snapshot.moveItem(id, afterItem: last)
            } else { return }
            dataSource.apply(snapshot, animatingDifferences: UIAccessibility.isReduceMotionEnabled == false)
            coordinator.drop(item.dragItem, toItemAt: target)
            UISelectionFeedbackGenerator().selectionChanged()
        }
        movedRowID = id
        movedSideways = sideways(coordinator.session)
        sections[sectionID]?.onReorder?(snapshot.itemIdentifiers(inSection: sectionID))
    }

    /// Dragging for VoiceOver.
    private func reorderingActions(rowID: String) -> [UIAccessibilityCustomAction] {
        guard canReorder(rowID), section(ofRow: rowID)?.onReorder != nil else { return [] }
        return [("list.moveUp", -1), ("list.moveDown", 1)].map { key, offset in
            UIAccessibilityCustomAction(name: AppStrings.localized(key)) { [weak self] _ in
                self?.move(rowID, by: offset) ?? false
            }
        }
    }

    /// Where the latest row went. A finger that is slow to scroll may move one too, so every list says it.
    func movedMessage(in rowIDs: [String], title: (String) -> String?) -> String {
        guard let index = movedRowID.flatMap(rowIDs.firstIndex) else { return "" }
        return Self.movedMessage(title(rowIDs[index]) ?? "", below: index > 0 ? title(rowIDs[index - 1]) : nil)
    }

    static func movedMessage(_ title: String, below above: String?) -> String {
        above.map { String(format: AppStrings.localized("list.moved.belowFormat"), title, $0) }
            ?? String(format: AppStrings.localized("list.moved.toTopFormat"), title)
    }

    private func move(_ id: String, by offset: Int) -> Bool {
        guard let section = section(ofRow: id), let onReorder = section.onReorder else { return false }
        var ids = section.rows.map(\.id).filter(canReorder)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return false }
        ids.swapAt(index, index + offset)
        movedRowID = id
        movedSideways = 0
        onReorder(ids)
        return true
    }

    /// The focused row acts on Return as well as on the space bar.
    override var keyCommands: [UIKeyCommand]? {
        let commands = super.keyCommands ?? []
        if isMultiSelecting { return commands + [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(endMultiSelecting))] }
        guard focusedRow?.onSelect != nil else { return commands }
        return commands + [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(chooseFocusedRow))]
    }

    private var focusedRow: ListRow? {
        (UIFocusSystem.focusSystem(for: collectionView)?.focusedItem as? UICollectionViewCell).flatMap(collectionView.indexPath).flatMap(row)
    }

    @objc private func endMultiSelecting() { setMultiSelecting(false) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(selectAll) ? isMultiSelecting : super.canPerformAction(action, withSender: sender)
    }

    override func selectAll(_: Any?) {
        for id in dataSource.snapshot().itemIdentifiers where rows[id]?.isSelectableInEditingMode == true {
            setEditingRowSelected(id, isSelected: true)
            didToggleEditingRow(id, isSelected: true)
        }
        editingSelectionDidChange()
    }

    @objc private func chooseFocusedRow() { focusedRow?.onSelect?() }

    func chooseFirstRow(inSections ids: [String]) {
        ids.lazy.compactMap { self.sections[$0]?.rows.first { $0.onSelect != nil } }.first?.onSelect?()
    }

    private func canReorder(_ id: String) -> Bool {
        collectionView.isEditing == false
            && rows[id]?.isReorderable == true
            && section(ofRow: id).map { $0.onReorder != nil || $0.reorderGroup != nil } == true
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(
        _: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
        atCurrentIndexPath _: IndexPath,
        toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
        destination(ofRowAt: original, proposed: proposed)
    }

    /// A dragged row stays among the reorderable rows of a section it may be in.
    private func destination(ofRowAt original: IndexPath, proposed: IndexPath) -> IndexPath {
        guard let sectionID = dataSource.sectionIdentifier(for: original.section), let section = sections[sectionID]
        else { return original }
        if proposed.section != original.section,
           let targetID = dataSource.sectionIdentifier(for: proposed.section), let target = sections[targetID],
           canMoveRows(from: sectionID, to: targetID)
        {
            // A section without such rows takes it below its title row.
            let first = target.rows.firstIndex(where: \.isReorderable) ?? min(1, target.rows.count)
            let end = target.rows.lastIndex(where: \.isReorderable).map { $0 + 1 } ?? first
            return IndexPath(item: min(max(proposed.item, first), end), section: proposed.section)
        }
        guard let first = section.rows.firstIndex(where: \.isReorderable),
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
        // A menu would open where a held finger goes next and run whatever it is lifted on. So
        // touch gets none on a row that can be moved, or one that would start another timer.
        let isTouch = collectionView.panGestureRecognizer.numberOfTouches > 0
        let opensOnTouch = canReorder(id) == false && row.contextMenu.contains { $0.group == .timer } == false
        guard row.contextMenu.isEmpty == false, isTouch == false || opensOnTouch else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            self?.rows[id].flatMap { RowAction.menu($0.contextMenu, title: $0.menuTitle) }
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

/// A `bottomBar` that takes every tap on it and in the gap around it. A toolbar passes on
/// those between its buttons, and the row below would open.
final class BottomToolbar: UIToolbar {
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.inset(by: .init(top: -8, left: 0, bottom: -16, right: 0)).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) ?? (self.point(inside: point, with: event) ? self : nil)
    }
}

private final class RowCell: UICollectionViewListCell {
    let icon = IconView()

    private(set) lazy var menuButton: UIButton = {
        let button = RowMenuButton(configuration: .plain())
        button.configuration?.image = UIImage(systemName: "ellipsis")
        // Without a text style of its own the symbol keeps the largest size it had.
        button.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .body)
        // The list sizes an accessory by its content.
        button.configuration?.contentInsets.top = 12
        button.configuration?.contentInsets.bottom = 12
        button.configuration?.baseForegroundColor = .secondaryLabel
        button.accessibilityLabel = AppStrings.localized("common.more")
        button.toolTip = button.accessibilityLabel
        button.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        button.frame.size = CGSize(width: Theme.minimumTarget, height: Theme.minimumTarget)
        return button
    }()

    private(set) lazy var chevron = DisclosureChevronView()

    var shownRowID: String?
    private var separatorLeading: NSLayoutConstraint?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        rowTarget(at: point, hit: super.hitTest(point, with: event), parts: [contentView] + subviews.filter { $0 is UIControl })
    }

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

/// Leaves the touches around a tab bar and the bar above it to them. A tap that just
/// misses those would open the row below, or start a line there.
class ListCollectionView: UICollectionView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        // What a page adds to the safe area for a button of its own is not theirs.
        guard let page = sequence(first: self as UIResponder, next: \.next).lazy.compactMap({ $0 as? UIViewController }).first,
              let tabs = page.tabBarController,
              point.y >= bounds.maxY - safeAreaInsets.bottom + page.additionalSafeAreaInsets.bottom
        else { return true }
        return tabs.tabBar.isHidden || tabs.tabBar.frame.midY < tabs.view.bounds.midY
    }

    /// A slow scroll that starts on a button scrolls. The system would keep the touch on the
    /// button, which then completes the task or starts its timer.
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }
}

/// When each row was finished, as its page was opened. A row that is ticked, or no longer is,
/// stays in its place until the page is left: what took its place would get a second tap.
/// What an undo changed goes back to where it belongs.
@MainActor
struct FinishedPlaces {
    private var places: [UUID: (place: Date?, last: Date?, undoneSteps: Int)] = [:]

    mutating func completedAt(_ id: UUID, now completedAt: Date?) -> Date? {
        let undoneSteps = UndoneSteps.shared.count
        var place = completedAt
        if let seen = places[id], seen.last == completedAt || seen.undoneSteps == undoneSteps { place = seen.place }
        places[id] = (place, completedAt, undoneSteps)
        return place
    }

    mutating func isFinished(_ id: UUID, now isFinished: Bool) -> Bool {
        completedAt(id, now: isFinished ? .distantPast : nil) != nil
    }

    mutating func settle() {
        places = [:]
    }
}
