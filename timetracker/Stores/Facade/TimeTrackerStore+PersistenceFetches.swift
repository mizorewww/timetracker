import Foundation
import SwiftData

extension TimeTrackerStore {
    func fetchSyncedPreferences() throws -> [SyncedPreference] {
        guard let modelContext else { return [] }
        return try modelContext.fetch(FetchDescriptor<SyncedPreference>()).deduplicatedByID()
    }

    func fetchChecklistItems() throws -> [ChecklistItem] {
        guard let modelContext else { return [] }
        return try modelContext.fetch(FetchDescriptor<ChecklistItem>())
            .visibleDeduplicatedByID()
    }

    /// The icon that counts for each checklist item.
    func fetchChecklistItemVisuals() throws -> [UUID: ChecklistItemVisual] {
        guard let modelContext else { return [:] }
        return try modelContext.fetch(FetchDescriptor<ChecklistItemVisual>())
            .deduplicatedByID()
            .logicalWinners(by: \.checklistItemID)
            .filter { $0.value.deletedAt == nil }
    }

    func fetchInboxItems() throws -> [InboxItem] {
        guard let modelContext else { return [] }
        return try modelContext.fetch(FetchDescriptor<InboxItem>()).visibleDeduplicatedByID()
    }

    func fetchInboxSuggestions() throws -> [InboxSuggestion] {
        guard let modelContext else { return [] }
        return try modelContext.fetch(FetchDescriptor<InboxSuggestion>())
            .visibleDeduplicatedByID()
    }

    func fetchCountdownEvents() throws -> [CountdownEvent] {
        guard let modelContext else { return [] }
        return try modelContext.fetch(FetchDescriptor<CountdownEvent>())
            .visibleDeduplicatedByID()
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date < rhs.date
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
    }
}
