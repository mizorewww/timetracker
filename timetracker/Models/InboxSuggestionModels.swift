import Foundation
import SwiftData

nonisolated enum InboxSuggestionDestinationKind: String, Sendable {
    case childTask
    case category
    case checklist
}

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

    init(
        item: InboxItem,
        destination: InboxManualRouteDestination,
        reason: String? = nil,
        iconName: String = "checkmark.circle",
        colorHex: String = "1677FF",
        modelID: String? = nil,
        generatedAt: Date = Date(),
        deviceID: String
    ) {
        id = UUID()
        inboxItemID = item.id
        inboxItemRevisionID = item.suggestionRevisionID
        let kind: InboxSuggestionDestinationKind
        (kind, destinationID) = switch destination {
        case let .childTask(parentTaskID): (.childTask, parentTaskID)
        case let .category(categoryID): (.category, categoryID)
        case let .checklist(taskID): (.checklist, taskID)
        }
        destinationKindRaw = kind.rawValue
        self.reason = reason
        self.iconName = iconName
        self.colorHex = colorHex
        self.modelID = modelID
        self.generatedAt = generatedAt
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }

    /// `nil` for a kind a newer version of the app added.
    var destination: InboxManualRouteDestination? {
        switch InboxSuggestionDestinationKind(rawValue: destinationKindRaw) {
        case .childTask: .childTask(parentTaskID: destinationID)
        case .category: .category(categoryID: destinationID)
        case .checklist: .checklist(taskID: destinationID)
        case nil: nil
        }
    }

    func applies(to item: InboxItem) -> Bool {
        deletedAt == nil && inboxItemID == item.id && inboxItemRevisionID == item.suggestionRevisionID
    }
}
