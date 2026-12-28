import Foundation

struct InboxStore {
    private(set) var items: [InboxItem] = []

    mutating func refresh(items: [InboxItem]) {
        self.items = items.sorted { lhs, rhs in
            (lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.sortOrder, rhs.createdAt, rhs.id)
        }
    }
}
