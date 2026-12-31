import Foundation

struct TaskCategoryMutationBaseline: Codable, Equatable, Sendable {
    let categoryID: UUID
    let clientMutationID: UUID

    init(category: TaskCategory) {
        categoryID = category.id
        clientMutationID = category.clientMutationID
    }
}

struct TaskCategoryEditorDraft: Codable, Equatable {
    let baseline: TaskCategoryMutationBaseline?
    var title: String
    var colorHex: String
    var iconName: String
    var includesInForecast: Bool

    init() {
        baseline = nil
        title = ""
        colorHex = ChecklistVisualSanitizer.defaultColor
        iconName = "square.grid.2x2"
        includesInForecast = true
    }

    init(category: TaskCategory) {
        baseline = TaskCategoryMutationBaseline(category: category)
        title = category.title
        colorHex = category.colorHex ?? ChecklistVisualSanitizer.defaultColor
        iconName = category.iconName ?? "square.grid.2x2"
        includesInForecast = category.includesInForecast
    }
}
