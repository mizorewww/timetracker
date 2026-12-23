import Foundation

struct InboxStore {
    private(set) var items: [InboxItem] = []
    private(set) var suggestions: [InboxSuggestion] = []
    /// The newest suggestion made for each item's current title.
    private(set) var suggestionByItemID: [UUID: InboxSuggestion] = [:]

    mutating func refresh(items: [InboxItem], suggestions: [InboxSuggestion]) {
        self.items = items.sorted { lhs, rhs in
            (lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.sortOrder, rhs.createdAt, rhs.id)
        }
        self.suggestions = suggestions
        rebuildSuggestionIndex()
    }

    mutating func refreshSuggestions(_ fetchedSuggestions: [InboxSuggestion], for inboxItemIDs: Set<UUID>) {
        suggestions = suggestions.filter { inboxItemIDs.contains($0.inboxItemID) == false } + fetchedSuggestions
        rebuildSuggestionIndex()
    }

    private mutating func rebuildSuggestionIndex() {
        let itemByID = items.latestByID()
        suggestionByItemID = suggestions.reduce(into: [:]) { result, suggestion in
            guard let item = itemByID[suggestion.inboxItemID], suggestion.applies(to: item) else { return }
            if let current = result[item.id], suggestion.isPreferredLogicalWinner(over: current) == false { return }
            result[item.id] = suggestion
        }
    }
}
