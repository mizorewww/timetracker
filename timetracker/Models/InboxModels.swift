import Foundation
import SwiftData

@Model
final class InboxItem {
    var id: UUID = UUID()
    /// Changes only when the title changes, so routing notices a rename.
    var suggestionRevisionID: UUID = UUID()
    /// Unused.
    var dismissedSuggestionRevisionID: UUID?
    var title: String = ""
    /// The task being tracked when it was captured.
    var trackedTaskID: UUID?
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
}
