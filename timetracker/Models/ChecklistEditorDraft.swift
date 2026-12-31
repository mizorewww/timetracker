import Foundation

nonisolated struct ChecklistEditorDraft: Identifiable, Codable, Equatable, Sendable {
    /// The stored item's ID, also for one that is not stored yet.
    let id: UUID
    var title: String
    var isCompleted: Bool
    var completedAt: Date?
    var iconName: String
    var colorHex: String

    nonisolated init(
        title: String = "",
        isCompleted: Bool = false,
        iconName: String = "checkmark.circle",
        colorHex: String = ChecklistVisualSanitizer.defaultColor
    ) {
        id = UUID()
        self.title = title
        self.isCompleted = isCompleted
        self.iconName = iconName
        self.colorHex = colorHex
    }

    nonisolated init(
        item: ChecklistItem,
        visual: ChecklistItemVisual? = nil
    ) {
        id = item.id
        title = item.title
        isCompleted = item.isCompleted
        completedAt = item.completedAt
        iconName = visual?.iconName ?? "checkmark.circle"
        colorHex = visual?.colorHex ?? ChecklistVisualSanitizer.defaultColor
    }
}
