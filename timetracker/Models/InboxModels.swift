import Foundation
import SwiftData

@Model
final class InboxItem {
    var id: UUID = UUID()
    /// Changes only when the title changes, so a suggestion or its dismissal
    /// applies to one title.
    var suggestionRevisionID: UUID = UUID()
    var dismissedSuggestionRevisionID: UUID?
    var title: String = ""
    var notes: String?
    var isCompleted: Bool = false
    var sortOrder: Double = 0
    var completedAt: Date?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(title: String, sortOrder: Double = 0, deviceID: String) {
        id = UUID()
        suggestionRevisionID = UUID()
        self.title = title
        self.sortOrder = sortOrder
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }

    /// Whether a suggestion may be requested, stored or shown for this item.
    var acceptsSuggestion: Bool {
        deletedAt == nil && isCompleted == false && dismissedSuggestionRevisionID != suggestionRevisionID
    }
}
