import Foundation

nonisolated struct InboxItemRecord: Encodable, Equatable, UserDataRecord {
    let id: UUID
    let suggestionRevisionID: UUID
    let dismissedSuggestionRevisionID: UUID?
    let title: String
    let notes: String?
    let isCompleted: Bool
    let sortOrder: Double
    let completedAt: Date?
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?

    init(_ model: InboxItem) {
        id = model.id
        suggestionRevisionID = model.suggestionRevisionID
        dismissedSuggestionRevisionID = model.dismissedSuggestionRevisionID
        title = model.title
        notes = model.notes
        isCompleted = model.isCompleted
        sortOrder = model.sortOrder
        completedAt = model.completedAt
        createdAt = model.createdAt
        updatedAt = model.updatedAt
        deletedAt = model.deletedAt
    }
}

nonisolated struct InboxSuggestionRecord: Encodable, Equatable, UserDataRecord {
    let id: UUID
    let inboxItemID: UUID
    let inboxItemRevisionID: UUID
    let destinationID: UUID
    let destinationKindRaw: String
    let reason: String?
    let iconName: String
    let colorHex: String
    let modelID: String?
    let generatedAt: Date
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?

    init(_ model: InboxSuggestion) {
        id = model.id
        inboxItemID = model.inboxItemID
        inboxItemRevisionID = model.inboxItemRevisionID
        destinationID = model.destinationID
        destinationKindRaw = model.destinationKindRaw
        reason = model.reason
        iconName = model.iconName
        colorHex = model.colorHex
        modelID = model.modelID
        generatedAt = model.generatedAt
        createdAt = model.createdAt
        updatedAt = model.updatedAt
        deletedAt = model.deletedAt
    }
}
