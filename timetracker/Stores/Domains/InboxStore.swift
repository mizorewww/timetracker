import Foundation

struct InboxStore {
    private(set) var items: [InboxItem] = []
    /// The newest suggestion made for each item's current title.
    private(set) var suggestionByItemID: [UUID: InboxSuggestion] = [:]

    mutating func refresh(items: [InboxItem], suggestions: [InboxSuggestion]) {
        self.items = items.sorted { lhs, rhs in
            (lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.sortOrder, rhs.createdAt, rhs.id)
        }
        let itemByID = items.latestByID()
        suggestionByItemID = suggestions
            .filter { suggestion in itemByID[suggestion.inboxItemID].map(suggestion.applies) ?? false }
            .logicalWinners(by: \.inboxItemID)
    }
}
