import Foundation
import SwiftData

/// The checklist item and icon that a suggestion was requested for.
struct ChecklistVisualSuggestionBaseline: Equatable {
    let itemID: UUID
    let itemMutationID: UUID
    let visualMutationID: UUID

    init(item: ChecklistItem, visual: ChecklistItemVisual) {
        itemID = item.id
        itemMutationID = item.clientMutationID
        visualMutationID = visual.clientMutationID
    }
}

@MainActor
struct StoreScopedChecklistCommandCoordinator {
    let session: StoreMutationSession

    /// Stores a suggested icon, unless the item or its icon changed since it
    /// was requested. Returns whether it was stored.
    func applyVisualSuggestion(
        baseline: ChecklistVisualSuggestionBaseline,
        result: LLMChecklistVisualSuggestionResult
    ) throws -> Bool {
        try session.withFreshMutationContext { context in
            let itemID = baseline.itemID
            let items = try context.fetch(FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.id == itemID }))
            let visuals = try context.fetch(
                FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { $0.checklistItemID == itemID })
            )
            guard let item = items.visibleDeduplicatedByID().first,
                  let visual = visuals.logicalWinners(by: \.checklistItemID)[itemID],
                  baseline == ChecklistVisualSuggestionBaseline(item: item, visual: visual),
                  ChecklistVisualSuggestionPolicy.shouldSuggest(item: item, visual: visual)
            else {
                return false
            }
            let now = Date()
            visual.iconName = ChecklistVisualSanitizer.sanitizedIcon(result.iconName)
            visual.colorHex = ChecklistVisualSanitizer.sanitizedColor(result.colorHex)
            visual.suggestionTitleSnapshot = ChecklistVisualSuggestionPolicy.normalizedTitle(item.title)
            visual.suggestionModelID = result.modelID
            visual.suggestionGeneratedAt = now
            visual.markMutated(at: now, deviceID: DeviceIdentity.current)
            return true
        }
    }
}
