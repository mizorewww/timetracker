import Foundation
import SwiftData

/// The item and suggestion a person saw when they accepted it.
struct InboxSuggestionApplyBaseline: Equatable {
    let itemID: UUID
    let itemMutationID: UUID
    let suggestionID: UUID
    let suggestionMutationID: UUID

    init(item: InboxItem, suggestion: InboxSuggestion) {
        itemID = item.id
        itemMutationID = item.clientMutationID
        suggestionID = suggestion.id
        suggestionMutationID = suggestion.clientMutationID
    }
}

extension StoreScopedInboxCommandCoordinator {
    /// Stores a model's answer unless the item was renamed, completed, deleted,
    /// dismissed or answered meanwhile, or the destination is gone; such an
    /// answer is dropped without an error. Reordering does not invalidate it.
    func storeGeneratedSuggestion(
        itemID: UUID,
        requestedRevisionID: UUID,
        result: LLMInboxSuggestionResult
    ) throws -> InboxMutationOutcome {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: itemID, context: context),
                  item.suggestionRevisionID == requestedRevisionID,
                  item.acceptsSuggestion,
                  try suggestions(for: item, context: context).contains(where: { $0.applies(to: item) }) == false,
                  try isAvailable(result.destination, context: context)
            else { return .unchanged }

            let now = mutationDate(for: item)
            try tombstoneSuggestions(for: item, context: context, now: now)
            context.insert(InboxSuggestion(
                item: item,
                destination: result.destination,
                reason: result.reason,
                iconName: ChecklistVisualSanitizer.sanitizedIcon(result.iconName),
                colorHex: ChecklistVisualSanitizer.sanitizedColor(result.colorHex),
                modelID: result.modelID,
                generatedAt: now,
                deviceID: deviceID
            ))
            return InboxMutationOutcome(affectedItemIDs: [itemID], didMutate: true)
        }
    }

    func applySuggestion(baseline: InboxSuggestionApplyBaseline) throws -> InboxManualRouteOutcome {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: baseline.itemID, context: context),
                  item.clientMutationID == baseline.itemMutationID,
                  item.acceptsSuggestion,
                  let suggestion = try suggestions(for: item, context: context)
                      .first(where: { $0.id == baseline.suggestionID && $0.applies(to: item) }),
                  suggestion.clientMutationID == baseline.suggestionMutationID,
                  let destination = suggestion.destination
            else { throw StoreScopedInboxMutationError.inboxChanged }
            return try move(item, to: destination, suggestion: suggestion, context: context)
        }
    }

    private func isAvailable(
        _ destination: InboxManualRouteDestination,
        context: ModelContext
    ) throws -> Bool {
        switch destination {
        case let .childTask(taskID), let .checklist(taskID):
            try trackableTasks(context: context).trackableIDs.contains(taskID)
        case let .category(categoryID):
            try SwiftDataTaskRepository(context: context, deviceID: deviceID).category(id: categoryID) != nil
        }
    }
}
