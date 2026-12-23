import UIKit

/// A page or form drawn as a list. Subclasses describe the list in
/// `makeSections()`; reading an `@Observable` value there refreshes the list
/// when it changes. Call `reload()` after changing local state.
class ListViewController: UIViewController, UICollectionViewDelegate {
    private typealias DataSource = UICollectionViewDiffableDataSource<String, String>
    private typealias Snapshot = NSDiffableDataSourceSnapshot<String, String>

    let listAppearance: UICollectionLayoutListConfiguration.Appearance
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private lazy var dataSource = makeDataSource()
    private var sections: [String: ListSection] = [:]
    private var rows: [String: ListRow] = [:]
    /// Updates wait while a context menu is open, so its row cannot move away.
    private var isMenuOpen = false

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

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .interactive
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        // The list ends above the keyboard, which makes UIKit scroll the edited
        // row into view.
        if listAppearance == .grouped || listAppearance == .insetGrouped { view.backgroundColor = Theme.background }
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        setContentScrollView(collectionView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Follows the keyboard: the guide rests on the safe area without one.
        let covered = view.bounds.maxY - view.keyboardLayoutGuide.layoutFrame.minY - view.safeAreaInsets.bottom
        let inset = max(0, covered)
        guard collectionView.contentInset.bottom != inset else { return }
        collectionView.contentInset.bottom = inset
        collectionView.verticalScrollIndicatorInsets.bottom = inset
    }

    override func updateProperties() {
        super.updateProperties()
        apply(makeSections())
    }

    func scrollToRow(_ id: String, at position: UICollectionView.ScrollPosition = .centeredVertically) {
        guard let indexPath = dataSource.indexPath(for: id) else { return }
        collectionView.scrollToItem(at: indexPath, at: position, animated: view.window != nil)
    }

    func cell(forRow id: String) -> UICollectionViewCell? {
        dataSource.indexPath(for: id).flatMap(collectionView.cellForItem)
    }

    // MARK: - Updates

    private func apply(_ newSections: [ListSection]) {
        guard isMenuOpen == false else { return }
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
        })
        // Rows without a `content` value refresh every time, so they say
        // nothing about whether the list looks different.
        let contentChanged = snapshot.reconfiguredItemIdentifiers.contains { newRows[$0]?.content != nil }
        let selectionChanged = newRows.values.contains { $0.isSelected != (oldRows[$0.id]?.isSelected ?? false) }
        let animates = oldRows.isEmpty == false && view.window != nil
            && (structureChanged || contentChanged || selectionChanged)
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

    // MARK: - Layout and cells

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            guard let self else { return nil }
            var configuration = UICollectionLayoutListConfiguration(appearance: listAppearance)
            if let id = dataSource.sectionIdentifier(for: index), let section = sections[id] {
                let hasHeader = section.header != nil || section.headerConfiguration != nil
                configuration.headerMode = hasHeader ? .supplementary : .none
                configuration.footerMode = section.footer == nil ? .none : .supplementary
            }
            configuration.leadingSwipeActionsConfigurationProvider = { [weak self] in
                self?.swipeActions(at: $0, side: \.leadingSwipe)
            }
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] in
                self?.swipeActions(at: $0, side: \.trailingSwipe)
            }
            return NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
        }
    }

    private func makeDataSource() -> DataSource {
        let cell = UICollectionView.CellRegistration<ListCell, String> { [weak self] cell, _, id in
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
        source.reorderingHandlers.canReorderItem = { [weak self] id in
            self?.section(ofRow: id)?.onReorder != nil
        }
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

    private func configure(_ cell: ListCell, rowID: String) {
        guard let row = rows[rowID] else { return }
        let tile = row.icon.map { icon in
            let tile = IconTileView(size: 30)
            // An accessory view has to be positioned by its frame.
            tile.translatesAutoresizingMaskIntoConstraints = true
            tile.frame.size = CGSize(width: 30, height: 30)
            tile.configure(symbol: icon.symbol, tint: icon.tint, style: icon.style)
            return UICellAccessory.customView(configuration: .init(customView: tile, placement: .leading()))
        }
        cell.accessories = [tile].compactMap(\.self) + row.accessories
        cell.indentationLevel = row.indentationLevel
        cell.accessibilityIdentifier = row.identifier
        cell.accessibilityHint = row.accessibilityHint
        if row.onSelect == nil {
            cell.accessibilityTraits.remove(.button)
        } else {
            cell.accessibilityTraits.insert(.button)
        }
        let swipes = (row.leadingSwipe + row.trailingSwipe).filter(\.isEnabled)
        cell.accessibilityCustomActions = swipes.map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in
                action.handler()
                return true
            }
        }
        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let cell = cell as? ListCell, let row = self?.rows[rowID] else { return }
            let update = {
                cell.contentConfiguration = row.configuration(state)
                cell.alignSeparator()
                cell.backgroundConfiguration = row.background?(state)
                    ?? cell.defaultBackgroundConfiguration().updated(for: state)
                cell.contentView.alpha = row.isStale ? 0.35 : 1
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
        configuration.performsFirstActionWithFullSwipe = first.allowsFullSwipe && first.isDestructive == false
        return configuration
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath).flatMap { rows[$0]?.onSelect } != nil
    }

    /// Taps only run the row's action; the highlight follows `isSelected`.
    func collectionView(_: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath).flatMap { rows[$0]?.onSelect }?()
        return false
    }

    func collectionView(_: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath).flatMap { rows[$0]?.onSelect }?()
        return false
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath),
              rows[id]?.menu.isEmpty == false
        else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            self?.rows[id].flatMap { RowAction.menu($0.menu) }
        }
    }

    func collectionView(
        _: UICollectionView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?
    ) {
        isMenuOpen = true
    }

    func collectionView(
        _: UICollectionView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let resume = { [weak self] in
            self?.isMenuOpen = false
            self?.reload()
        }
        if let animator { animator.addCompletion(resume) } else { resume() }
    }
}

private final class ListCell: UICollectionViewListCell {
    var shownRowID: String?
    private var separatorLeading: NSLayoutConstraint?

    /// System content starts the separator below its text; custom content does
    /// the same here instead of starting it below the icon.
    func alignSeparator() {
        separatorLeading?.isActive = false
        separatorLeading = contentView is UIListContentView ? nil : separatorLayoutGuide.leadingAnchor
            .constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor)
        separatorLeading?.isActive = true
    }
}
