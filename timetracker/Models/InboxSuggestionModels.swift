import Foundation
import SwiftData

/// Unused: kept because the published schema has it.
@Model
final class InboxSuggestion {
    var id: UUID = UUID()
    var inboxItemID: UUID = UUID()
    /// The item's title revision this suggestion was made for.
    var inboxItemRevisionID: UUID = UUID()
    /// The task or category it points to, by `destinationKindRaw`.
    var destinationID: UUID = UUID()
    var destinationKindRaw: String = ""
    var reason: String?
    var iconName: String = "checkmark.circle"
    var colorHex: String = "1677FF"
    var modelID: String?
    var generatedAt: Date = Date()
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init() {}
}
