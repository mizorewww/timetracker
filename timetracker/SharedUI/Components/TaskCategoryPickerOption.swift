import Foundation

struct TaskCategoryPickerOption: Identifiable, Equatable {
    let id: UUID
    let title: String
    let iconName: String
    let colorHex: String?

    init(
        id: UUID,
        title: String,
        iconName: String,
        colorHex: String? = nil
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.colorHex = colorHex
    }
}
