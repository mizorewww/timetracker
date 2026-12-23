import Foundation

extension TimeTrackerStore {
    var openInboxItems: [InboxItem] {
        inboxItems.filter { $0.isCompleted == false }
    }

    var openInboxItemCount: Int {
        inboxItems.count { $0.isCompleted == false }
    }

    var completedInboxItems: [InboxItem] {
        inboxItems.filter(\.isCompleted)
    }

    func inboxSuggestion(for item: InboxItem) -> InboxSuggestion? {
        item.acceptsSuggestion ? inboxDomainStore.suggestionByItemID[item.id] : nil
    }

    func inboxSuggestionFailureMessage(for item: InboxItem) -> String? {
        guard item.deletedAt == nil,
              item.isCompleted == false,
              inboxSuggestionInFlightIDs.contains(item.id) == false,
              inboxSuggestion(for: item) == nil
        else {
            return nil
        }
        return inboxSuggestionFailureByItemID[item.id]
    }

    func clearInboxSuggestionFailure(_ item: InboxItem) {
        inboxSuggestionFailureByItemID[item.id] = nil
    }
}
