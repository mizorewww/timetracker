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
}
