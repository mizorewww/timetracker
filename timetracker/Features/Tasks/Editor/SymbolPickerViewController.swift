import UIKit

extension ListRow {
    /// Shows a symbol in its color; `onSelect` opens a `SymbolPickerViewController`.
    static func symbolPicker(
        id: String,
        title: String = AppStrings.localized("editor.task.symbolColor"),
        symbolName: String,
        colorHex: String,
        identifier: String,
        onSelect: @escaping () -> Void
    ) -> ListRow {
        let visual = TaskVisualPresentation(iconName: symbolName, colorHex: colorHex)
        var row = ListRow.control(id: id, title: title, make: { IconTileView() }, update: { $0.configure(visual) })
        row.content = [AnyHashable(title), AnyHashable(visual)]
        row.identifier = identifier
        row.accessories = [.disclosureIndicator()]
        row.onSelect = onSelect
        return row
    }
}

/// Chooses an SF Symbol and a color. Push it; every choice is reported at once.
final class SymbolPickerViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating,
    UIPopoverPresentationControllerDelegate
{
    private var symbolName: String
    private var colorHex: String
    /// Offers the default symbol of a checklist item as none.
    private let offersNone: Bool
    private let onChange: (_ symbolName: String, _ colorHex: String) -> Void
    private let search = UISearchController()
    private var hasShownSelection = false
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout())
    private lazy var dataSource = makeDataSource()
    private lazy var colorButton = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.openPalette() })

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
        colorButton.accessibilityLabel = AppStrings.localized("editor.symbol.color")
        colorButton.accessibilityIdentifier = "symbol.picker.color.well"
        navigationItem.rightBarButtonItem = colorButton

        search.searchResultsUpdater = self
        search.updatesWhenEditingEnds()
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        search.searchBar.placeholder = AppStrings.localized("editor.symbol.search")
        search.searchBar.autocapitalizationType = .none
        search.searchBar.searchTextField.accessibilityIdentifier = "symbol.picker.search"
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
        view.accessibilityIdentifier = "symbol.picker.view"
        view.backgroundColor = Theme.background
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        // Symbols must not show through the search field.
        collectionView.topEdgeEffect.style = .hard
        collectionView.accessibilityIdentifier = "symbol.picker.symbols"
        collectionView.pin(to: view)
        setContentScrollView(collectionView)
        showSymbols(matching: "")
        updateColorButton()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The page appears before the grid has a size to scroll in.
        guard hasShownSelection == false, collectionView.bounds.isEmpty == false else { return }
        hasShownSelection = true
        guard let indexPath = dataSource.indexPath(for: symbolName) else { return }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: .centeredVertically)
    }

    func updateSearchResults(for searchController: UISearchController) {
        showSymbols(matching: (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func showSymbols(matching query: String) {
        let none = offersNone ? ChecklistVisualSanitizer.defaultIcon : nil
        let all = SymbolCatalog.symbolNames.filter { $0 != none }
        let symbols = query.isEmpty ? [none].compactMap(\.self) + all : all.filter { symbol in
            symbol.localizedCaseInsensitiveContains(query)
                || SymbolCatalog.searchKeywords[symbol]?.contains {
                    $0.localizedCaseInsensitiveContains(query)
                } == true
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(symbols)
        guard snapshot.itemIdentifiers != dataSource.snapshot().itemIdentifiers else { return }
        if view.window == nil {
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            Motion.animate(collectionView) { [self] in
                dataSource.apply(snapshot, animatingDifferences: UIAccessibility.isReduceMotionEnabled == false)
                collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
                    .compactMap { $0 as? UICollectionViewListCell }
                    .forEach(configureHeader)
            }
        }
        if symbols.isEmpty != (contentUnavailableConfiguration != nil) {
            Motion.crossfade(view) { self.contentUnavailableConfiguration = symbols.isEmpty
                ? UIContentUnavailableConfiguration.search() : nil
            }
        }
        guard let indexPath = dataSource.indexPath(for: symbolName) else { return }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
    }

    // MARK: - Grid

    private static func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let columns = max(1, Int((environment.container.effectiveContentSize.width - 24) / 52))
            let row = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(52)),
                repeatingSubitem: .init(layoutSize: .init(
                    widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                    heightDimension: .fractionalHeight(1)
                )),
                count: columns
            )
            let section = NSCollectionLayoutSection(group: row)
            section.contentInsets = .init(top: 4, leading: 12, bottom: 12, trailing: 12)
            section.boundarySupplementaryItems = [.init(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(36)),
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )]
            return section
        }
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Int, String> {
        let cell = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, symbol in
            cell.isAccessibilityElement = true
            cell.accessibilityIdentifier = "symbol.picker.symbol.\(symbol)"
            let isNone = self?.offersNone == true && symbol == ChecklistVisualSanitizer.defaultIcon
            let shown = isNone ? "square.dashed" : symbol
            cell.accessibilityLabel = isNone
                ? AppStrings.localized("editor.symbol.none")
                : String.localizedStringWithFormat(AppStrings.localized("editor.symbol.symbolValue"), symbol)
            var wasSelected: Bool?
            cell.configurationUpdateHandler = { cell, state in
                guard let hex = self?.colorHex else { return }
                if let wasSelected, wasSelected != state.isSelected {
                    Motion.animate(cell) { Self.style(cell, symbol: shown, hex: hex, state: state) }
                } else {
                    Self.style(cell, symbol: shown, hex: hex, state: state)
                }
                wasSelected = state.isSelected
            }
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in self?.configureHeader(header) }
        let source = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) {
            $0.dequeueConfiguredReusableCell(using: cell, for: $1, item: $2)
        }
        source.supplementaryViewProvider = { view, _, indexPath in
            view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        return source
    }

    private func configureHeader(_ header: UICollectionViewListCell) {
        var content = UIListContentConfiguration.header()
        content.text = AppStrings.localized("editor.symbol.sfSymbols")
        if search.searchBar.text?.isEmpty == false {
            content.secondaryText = dataSource.snapshot().numberOfItems.formatted()
        }
        content.prefersSideBySideTextAndSecondaryText = true
        header.contentConfiguration = content
    }

    private static func style(
        _ cell: UICollectionViewCell,
        symbol: String,
        hex: String,
        state: UICellConfigurationState
    ) {
        let color = UIColor.task(hex: hex) ?? .systemBlue
        cell.accessibilityTraits = state.isSelected ? [.button, .selected] : .button
        cell.contentConfiguration = ViewConfiguration<UIImageView>(insets: .zero) { view in
            view.contentMode = .center
            view.preferredSymbolConfiguration = .init(pointSize: 20)
            view.image = UIImage(systemName: symbol)
            view.tintColor = state.isSelected ? .onTaskColor : color
            view.transform = state.isSelected ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
        }
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = state.isSelected
            ? color
            : .secondaryLabel.withAlphaComponent(state.isHighlighted ? 0.2 : 0.1)
        background.cornerRadius = 10
        background.backgroundInsets = .init(top: 4, leading: 4, bottom: 4, trailing: 4)
        cell.backgroundConfiguration = background
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let symbol = dataSource.itemIdentifier(for: indexPath) else { return }
        symbolName = symbol
        UISelectionFeedbackGenerator().selectionChanged()
        search.searchBar.resignFirstResponder()
        onChange(symbolName, colorHex)
    }

    // MARK: - Color

    private func updateColorButton() {
        // The bar draws a tinted image in a color of its own.
        colorButton.image = UIImage(systemName: "circle.fill")?
            .withTintColor(UIColor(swatchHex: colorHex), renderingMode: .alwaysOriginal)
        colorButton.accessibilityValue = TaskColorPalette.accessibilityName(for: colorHex)
    }

    private func openPalette() {
        search.searchBar.resignFirstResponder()
        let previousHex = colorHex
        let palette = ColorPaletteViewController(colorHex: colorHex, onSelect: { [weak self] hex in
            guard let self else { return }
            colorHex = hex
            updateColorButton()
            Motion.crossfade(collectionView) {
                self.collectionView.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
                self.collectionView.layoutIfNeeded()
            }
        }, onClose: { [weak self] in
            guard let self, colorHex != previousHex else { return }
            onChange(symbolName, colorHex)
        })
        palette.modalPresentationStyle = .popover
        palette.popoverPresentationController?.sourceItem = colorButton
        palette.popoverPresentationController?.delegate = self
        // From the search while it is open; UIKit refuses to present beside it.
        topmostPresented.present(palette, animated: true)
    }

    func adaptivePresentationStyle(
        for _: UIPresentationController,
        traitCollection _: UITraitCollection
    ) -> UIModalPresentationStyle {
        .none
    }
}
