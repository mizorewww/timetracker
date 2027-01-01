import UIKit

/// A list page with a search bar. `makeSections()` reads `query`.
class SearchableListViewController: ListViewController, UISearchResultsUpdating {
    /// The trimmed search text.
    private(set) var query = ""
    private let search = UISearchController()

    /// Rows must not show through the search field, and nothing is below it at the top.
    func scrollViewDidScroll(_: UIScrollView) {
        let isAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top
        let style: UIScrollEdgeEffect.Style = isAtTop ? .automatic : .hard
        if collectionView.topEdgeEffect.style != style { collectionView.topEdgeEffect.style = style }
    }

    override func updateProperties() {
        super.updateProperties()
        // A low screen has room for the field beside the title, and too little for a bar above the rows.
        // A field that moves while it is used loses its text.
        guard search.isActive == false else { return }
        navigationItem.searchBarPlacementAllowsToolbarIntegration = traitCollection.verticalSizeClass != .compact
    }

    /// `isAtBottom` puts the field into the toolbar of the page.
    func installSearch(prompt: String, isAtBottom: Bool = false) {
        search.searchResultsUpdater = self
        search.updatesWhenEditingEnds()
        // The page keeps its title on a wide screen, or with the field below.
        search.hidesNavigationBarDuringPresentation = traitCollection.userInterfaceIdiom == .phone && isAtBottom == false
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = prompt
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = isAtBottom ? .integrated : .stacked
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    /// Find in the Edit menu.
    override func find(_: Any?) {
        search.searchBar.becomeFirstResponder()
    }

    func clearSearch() {
        search.searchBar.text = ""
        updateSearchResults(for: search)
    }

    func updateSearchResults(for searchController: UISearchController) {
        guard let text = searchController.enteredText, text != query else { return }
        query = text
        reload()
    }
}

extension UISearchController {
    /// The trimmed text. Nil while an input method composes it: no name has the letters of its sound.
    var enteredText: String? {
        guard searchBar.searchTextField.markedTextRange == nil else { return nil }
        return (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// On the Mac, Escape empties the field but reports no update.
    func updatesWhenEditingEnds() {
        searchBar.searchTextField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            searchResultsUpdater?.updateSearchResults(for: self)
        }, for: .editingDidEnd)
    }
}
