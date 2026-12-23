import UIKit

/// A list page with a search bar. `makeSections()` reads `query`.
class SearchableListViewController: ListViewController, UISearchResultsUpdating {
    /// The trimmed search text.
    private(set) var query = ""
    private let search = UISearchController()

    func installSearch(prompt: String, identifier: String? = nil, isAlwaysVisible: Bool = false) {
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = prompt
        search.searchBar.searchTextField.accessibilityIdentifier = identifier
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.hidesSearchBarWhenScrolling = isAlwaysVisible == false
        definesPresentationContext = true
    }

    func clearSearch() {
        search.searchBar.text = ""
        updateSearchResults(for: search)
    }

    /// Covers the page when nothing can be listed; nil shows the list.
    func showEmptyState(_ configuration: UIContentUnavailableConfiguration?) {
        var configuration = configuration
        configuration?.background.backgroundColor = Theme.background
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
