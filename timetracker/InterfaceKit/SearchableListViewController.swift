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

    func installSearch(prompt: String) {
        search.searchResultsUpdater = self
        search.updatesWhenEditingEnds()
        // The page keeps its title on a wide screen.
        search.hidesNavigationBarDuringPresentation = traitCollection.userInterfaceIdiom == .phone
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = prompt
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = .stacked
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

    /// Covers the page when nothing can be listed; nil shows the list.
    func showEmptyState(_ configuration: UIContentUnavailableConfiguration?) {
        var configuration = configuration
        configuration?.background.backgroundColor = view.backgroundColor ?? Theme.background
        if (contentUnavailableConfiguration == nil) == (configuration == nil) {
            contentUnavailableConfiguration = configuration
        } else {
            Motion.crossfade(view) { self.contentUnavailableConfiguration = configuration }
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query else { return }
        query = text
        reload()
    }
}

extension UISearchController {
    /// On the Mac, Escape empties the field but reports no update.
    func updatesWhenEditingEnds() {
        searchBar.searchTextField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            searchResultsUpdater?.updateSearchResults(for: self)
        }, for: .editingDidEnd)
    }
}
