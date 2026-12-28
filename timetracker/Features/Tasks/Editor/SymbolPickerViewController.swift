import SnapKit
import UIKit

extension ListRow {
    /// Shows a symbol in its color; `onSelect` opens a `SymbolPickerViewController`.
    static func symbolPicker(
        id: String,
        title: String = AppStrings.localized("editor.task.symbolColor"),
        symbolName: String,
        colorHex: String,
        onSelect: @escaping () -> Void
    ) -> ListRow {
        let visual = TaskVisualPresentation(iconName: symbolName, colorHex: colorHex)
        var row = ListRow.control(id: id, title: title, make: { IconView() }, update: { $0.configure(visual) })
        row.content = [AnyHashable(title), AnyHashable(visual)]
        row.accessories = [.disclosureIndicator()]
        row.onSelect = onSelect
        return row
    }
}

/// Chooses an SF Symbol and a color, styled after Apple Reminders / Shortcuts:
/// a horizontal color swatch strip pinned at the top, and categorized SF Symbol
/// grids below with search and a category jump menu.
final class SymbolPickerViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating {
    private nonisolated enum Section: Hashable, Sendable {
        case defaultSymbol
        case category(String)
        case search
    }

    private nonisolated struct Item: Hashable, Sendable {
        let section: Section
        let symbol: String
    }

    private var symbolName: String
    private var colorHex: String
    /// Offers the default symbol of a checklist item as none.
    private let offersNone: Bool
    private let onChange: (_ symbolName: String, _ colorHex: String) -> Void
    private let search = UISearchController()
    private var currentQuery = ""
    private var hasShownSelection = false
    private let categoriesByKey = Dictionary(uniqueKeysWithValues: SymbolCatalog.categories.map { ($0.key, $0) })

    private let colorBar = UIView()
    private let colorScrollView = UIScrollView()
    private let colorStack = UIStackView()
    private var swatchButtons: [String: UIButton] = [:]
    private let colorWell = UIColorWell()
    private let emptyOverlay = UIView()

    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout())
    private lazy var dataSource = makeDataSource()
    private lazy var categoryJumpButton: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "list.bullet"),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.makeCategoryJumpActions() ?? [])
                },
            ])
        )
        item.accessibilityLabel = AppStrings.localized("editor.symbol.categories")
        return item
    }()

    init(
        symbolName: String,
        colorHex: String,
        offersNone: Bool = false,
        onChange: @escaping (_ symbolName: String, _ colorHex: String) -> Void
    ) {
        self.offersNone = offersNone
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("editor.symbol.title")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = categoryJumpButton

        search.searchResultsUpdater = self
        search.updatesWhenEditingEnds()
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        search.searchBar.placeholder = AppStrings.localized("editor.symbol.search")
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        setUpColorBar()

        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.topEdgeEffect.style = .hard
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.top.equalTo(colorBar.snp.bottom)
            make.horizontalEdges.bottom.equalToSuperview()
        }
        setContentScrollView(collectionView)

        emptyOverlay.backgroundColor = Theme.background
        emptyOverlay.isHidden = true
        view.addSubview(emptyOverlay)
        emptyOverlay.snp.makeConstraints { make in
            make.edges.equalTo(collectionView)
        }

        showSymbols(matching: "")
        updateColorSelection()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard hasShownSelection == false, collectionView.bounds.isEmpty == false else { return }
        hasShownSelection = true
        scrollSelectedColorIntoView(animated: false)
        scrollSelectedSymbolIntoView()
    }

    // MARK: - Color Bar

    private func setUpColorBar() {
        colorBar.backgroundColor = .secondarySystemGroupedBackground
        view.addSubview(colorBar)
        colorBar.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top)
            make.horizontalEdges.equalToSuperview()
            make.height.equalTo(58)
        }

        let hairline = UIView()
        hairline.backgroundColor = .separator
        colorBar.addSubview(hairline)
        hairline.snp.makeConstraints { make in
            make.horizontalEdges.bottom.equalToSuperview()
            make.height.equalTo(1 / max(traitCollection.displayScale, 1))
        }

        colorScrollView.showsHorizontalScrollIndicator = false
        colorScrollView.alwaysBounceHorizontal = true
        colorScrollView.contentInset = .init(top: 0, left: 12, bottom: 0, right: 12)
        colorBar.addSubview(colorScrollView)
        colorScrollView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(hairline.snp.top)
        }

        colorStack.axis = .horizontal
        colorStack.alignment = .center
        colorStack.spacing = 4
        colorScrollView.addSubview(colorStack)
        colorStack.snp.makeConstraints { make in
            make.edges.equalTo(colorScrollView.contentLayoutGuide)
            make.height.equalTo(colorScrollView.frameLayoutGuide)
        }

        for hex in TaskColorPalette.hexValues {
            let button = makeSwatchButton(hex: hex)
            swatchButtons[hex] = button
            colorStack.addArrangedSubview(button)
        }

        colorWell.supportsAlpha = false
        colorWell.title = AppStrings.localized("editor.symbol.customColor")
        colorWell.accessibilityLabel = colorWell.title
        colorWell.addAction(UIAction { [weak self] _ in
            guard let self, let color = colorWell.selectedColor else { return }
            var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            let hex = TaskColorPalette.hex(red: Float(red), green: Float(green), blue: Float(blue))
            applyColor(hex, fromWell: true)
        }, for: .valueChanged)

        let wellContainer = UIView()
        wellContainer.addSubview(colorWell)
        wellContainer.snp.makeConstraints { make in
            make.size.equalTo(Theme.minimumTarget)
        }
        colorWell.snp.makeConstraints { make in
            make.center.equalToSuperview()
        }
        colorStack.addArrangedSubview(wellContainer)
    }

    private func makeSwatchButton(hex: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        config.background.backgroundColor = UIColor(swatchHex: hex)
        config.background.strokeColor = .label.withAlphaComponent(0.14)
        config.background.strokeWidth = 1
        config.background.backgroundInsets = .init(top: 7, leading: 7, bottom: 7, trailing: 7)
        config.background.cornerRadius = 15
        config.cornerStyle = .fixed
        config.preferredSymbolConfigurationForImage = .init(pointSize: 13, weight: .bold)
        config.baseForegroundColor = .contrasting(withSwatchHex: hex)
        let button = PressableButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.applyColor(hex, fromWell: false)
        })
        button.accessibilityLabel = TaskColorPalette.accessibilityName(for: hex)
        button.snp.makeConstraints { make in
            make.size.equalTo(Theme.minimumTarget)
        }
        return button
    }

    private func applyColor(_ hex: String, fromWell: Bool) {
        let normalized = TaskColorPalette.normalizedHex(hex) ?? hex
        guard TaskColorPalette.normalizedHex(colorHex) != normalized else { return }
        colorHex = normalized
        updateColorSelection(updateWell: fromWell == false)
        Motion.crossfade(collectionView) {
            self.collectionView.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
            self.collectionView.layoutIfNeeded()
        }
        onChange(symbolName, colorHex)
    }

    private func updateColorSelection(updateWell: Bool = true) {
        let normalized = TaskColorPalette.normalizedHex(colorHex)
        for (hex, button) in swatchButtons {
            let isSelected = normalized == hex
            var config = button.configuration
            config?.image = isSelected ? UIImage(systemName: "checkmark") : nil
            config?.background.strokeColor = isSelected ? .label.withAlphaComponent(0.45) : .label.withAlphaComponent(0.14)
            config?.background.strokeWidth = isSelected ? 2 : 1
            button.configuration = config
            if isSelected {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
        if updateWell {
            colorWell.selectedColor = UIColor(swatchHex: colorHex)
        }
    }

    private func scrollSelectedColorIntoView(animated: Bool) {
        guard let normalized = TaskColorPalette.normalizedHex(colorHex),
              let button = swatchButtons[normalized]
        else { return }
        colorScrollView.layoutIfNeeded()
        let targetX = button.frame.midX - colorScrollView.bounds.width / 2
        let minX = -colorScrollView.adjustedContentInset.left
        let maxX = max(
            minX,
            colorScrollView.contentSize.width - colorScrollView.bounds.width + colorScrollView.adjustedContentInset.right
        )
        colorScrollView.setContentOffset(CGPoint(x: min(max(targetX, minX), maxX), y: 0), animated: animated)
    }

    // MARK: - Search & Snapshot

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != currentQuery else { return }
        currentQuery = query
        showSymbols(matching: query)
    }

    private func showSymbols(matching query: String) {
        categoryJumpButton.isEnabled = query.isEmpty
        let none = offersNone ? ChecklistVisualSanitizer.defaultIcon : nil
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()

        if query.isEmpty {
            if let none {
                snapshot.appendSections([.defaultSymbol])
                snapshot.appendItems([Item(section: .defaultSymbol, symbol: none)], toSection: .defaultSymbol)
            }
            for category in SymbolCatalog.categories {
                let symbols = none == nil ? category.symbols : category.symbols.filter { $0 != none }
                guard symbols.isEmpty == false else { continue }
                let section = Section.category(category.key)
                snapshot.appendSections([section])
                snapshot.appendItems(symbols.map { Item(section: section, symbol: $0) }, toSection: section)
            }
        } else {
            let categoryMatches = Set(
                SymbolCatalog.categories
                    .filter { $0.localizedTitle.localizedStandardContains(query) }
                    .flatMap(\.symbols)
            )
            let matches = SymbolCatalog.symbolNames.filter { symbol in
                guard symbol != none else { return false }
                return symbol.localizedCaseInsensitiveContains(query)
                    || categoryMatches.contains(symbol)
                    || SymbolCatalog.searchKeywords[symbol]?.contains {
                        $0.localizedCaseInsensitiveContains(query)
                    } == true
            }
            if matches.isEmpty == false {
                snapshot.appendSections([.search])
                snapshot.appendItems(matches.map { Item(section: .search, symbol: $0) }, toSection: .search)
            }
        }

        let isEmpty = snapshot.numberOfItems == 0
        if view.window == nil {
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            Motion.animate(collectionView) { [self] in
                dataSource.apply(snapshot, animatingDifferences: UIAccessibility.isReduceMotionEnabled == false)
                refreshVisibleHeaders()
            }
        }
        updateEmptyState(isEmpty: isEmpty)
    }

    private func updateEmptyState(isEmpty: Bool) {
        let showsEmpty = isEmpty
        if showsEmpty, emptyOverlay.subviews.isEmpty {
            let content = UIContentUnavailableView(configuration: .search())
            content.pin(to: emptyOverlay)
        }
        guard emptyOverlay.isHidden == showsEmpty else { return }
        Motion.crossfade(view) {
            self.emptyOverlay.isHidden = showsEmpty == false
        }
    }

    private func scrollSelectedSymbolIntoView() {
        let snapshot = dataSource.snapshot()
        guard let item = snapshot.itemIdentifiers.first(where: { $0.symbol == symbolName }),
              let indexPath = dataSource.indexPath(for: item)
        else { return }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
    }

    // MARK: - Category Jump Menu

    private func makeCategoryJumpActions() -> [UIMenuElement] {
        let activeKey = currentTopCategoryKey()
        return SymbolCatalog.categories.map { category in
            UIAction(
                title: category.localizedTitle,
                image: UIImage(systemName: category.icon),
                state: category.key == activeKey ? .on : .off
            ) { [weak self] _ in
                self?.jumpToCategory(key: category.key)
            }
        }
    }

    private func currentTopCategoryKey() -> String? {
        let visibleTop = collectionView.indexPathsForVisibleItems.min()
        guard let sectionIndex = visibleTop?.section,
              let section = dataSource.sectionIdentifier(for: sectionIndex),
              case let .category(key) = section
        else { return nil }
        return key
    }

    private func jumpToCategory(key: String) {
        search.searchBar.resignFirstResponder()
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.category(key)) else { return }
        let headerIndexPath = IndexPath(item: 0, section: sectionIndex)
        collectionView.layoutIfNeeded()
        if let attrs = collectionView.layoutAttributesForSupplementaryElement(
            ofKind: UICollectionView.elementKindSectionHeader,
            at: headerIndexPath
        ) {
            let minY = -collectionView.adjustedContentInset.top
            let maxY = max(
                minY,
                collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom
            )
            let targetY = min(max(attrs.frame.minY - collectionView.adjustedContentInset.top, minY), maxY)
            collectionView.setContentOffset(
                CGPoint(x: 0, y: targetY),
                animated: UIAccessibility.isReduceMotionEnabled == false
            )
        } else {
            collectionView.scrollToItem(
                at: headerIndexPath,
                at: .top,
                animated: UIAccessibility.isReduceMotionEnabled == false
            )
        }
    }

    // MARK: - Grid

    private static func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = max(1, Int((width - 24) / 52))
            let row = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(52)),
                repeatingSubitem: .init(layoutSize: .init(
                    widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                    heightDimension: .fractionalHeight(1)
                )),
                count: columns
            )
            let section = NSCollectionLayoutSection(group: row)
            section.contentInsets = .init(top: 4, leading: 12, bottom: 16, trailing: 12)
            section.boundarySupplementaryItems = [.init(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(40)),
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )]
            return section
        }
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Section, Item> {
        let cell = UICollectionView.CellRegistration<UICollectionViewCell, Item> { [weak self] cell, _, item in
            cell.isAccessibilityElement = true
            let isNone = self?.offersNone == true && item.symbol == ChecklistVisualSanitizer.defaultIcon
            let shown = isNone ? "square.dashed" : item.symbol
            cell.accessibilityLabel = isNone
                ? AppStrings.localized("editor.symbol.none")
                : String.localizedStringWithFormat(AppStrings.localized("editor.symbol.symbolValue"), item.symbol)
            var wasSelected: Bool?
            cell.configurationUpdateHandler = { [weak self] cell, state in
                guard let self else { return }
                let isChosen = item.symbol == symbolName
                if let wasSelected, wasSelected != isChosen {
                    Motion.animate(cell) {
                        Self.style(cell, symbol: shown, hex: self.colorHex, isChosen: isChosen, isHighlighted: state.isHighlighted)
                    }
                } else {
                    Self.style(cell, symbol: shown, hex: colorHex, isChosen: isChosen, isHighlighted: state.isHighlighted)
                }
                wasSelected = isChosen
            }
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            self?.configureHeader(header, at: indexPath)
        }
        let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            $0.dequeueConfiguredReusableCell(using: cell, for: $1, item: $2)
        }
        source.supplementaryViewProvider = { view, _, indexPath in
            view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        return source
    }

    private func refreshVisibleHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(
            ofKind: UICollectionView.elementKindSectionHeader
        ) {
            guard let header = collectionView.supplementaryView(
                forElementKind: UICollectionView.elementKindSectionHeader,
                at: indexPath
            ) as? UICollectionViewListCell else { continue }
            configureHeader(header, at: indexPath)
        }
    }

    private func configureHeader(_ header: UICollectionViewListCell, at indexPath: IndexPath) {
        guard let section = dataSource.sectionIdentifier(for: indexPath.section) else { return }
        var content = UIListContentConfiguration.prominentInsetGroupedHeader()
        content.textProperties.font = Theme.font(.headline, weight: .semibold)
        content.textProperties.color = .label
        content.directionalLayoutMargins = .init(top: 10, leading: 6, bottom: 4, trailing: 6)
        switch section {
        case .defaultSymbol:
            content.text = AppStrings.localized("editor.symbol.defaultSection")
            content.image = nil
        case let .category(key):
            let category = categoriesByKey[key]
            content.text = category?.localizedTitle ?? key
            content.image = category.flatMap { UIImage(systemName: $0.icon) }
            content.imageProperties.tintColor = .secondaryLabel
            content.imageProperties.preferredSymbolConfiguration = .init(textStyle: .subheadline)
            content.imageToTextPadding = 8
        case .search:
            content.text = AppStrings.localized("tasks.searchResults")
            content.secondaryText = dataSource.snapshot().numberOfItems.formatted()
            content.prefersSideBySideTextAndSecondaryText = true
            content.image = nil
        }
        header.contentConfiguration = content
        header.accessibilityTraits = .header
    }

    private static func style(
        _ cell: UICollectionViewCell,
        symbol: String,
        hex: String,
        isChosen: Bool,
        isHighlighted: Bool
    ) {
        let color = UIColor.task(hex: hex) ?? .systemBlue
        cell.accessibilityTraits = isChosen ? [.button, .selected] : .button
        cell.contentConfiguration = ViewConfiguration<UIImageView>(insets: .zero) { view in
            view.contentMode = .center
            view.preferredSymbolConfiguration = .init(pointSize: 20)
            view.image = UIImage(systemName: symbol)
            view.tintColor = isChosen ? .onTaskColor : color
            view.transform = isChosen ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
        }
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = isChosen
            ? color
            : (isHighlighted ? .quaternarySystemFill : .clear)
        background.cornerRadius = 12
        background.backgroundInsets = .init(top: 4, leading: 4, bottom: 4, trailing: 4)
        cell.backgroundConfiguration = background
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        symbolName = item.symbol
        UISelectionFeedbackGenerator().selectionChanged()
        search.searchBar.resignFirstResponder()
        collectionView.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
        onChange(symbolName, colorHex)
    }
}
