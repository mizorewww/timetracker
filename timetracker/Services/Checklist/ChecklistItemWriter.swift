import Foundation
import SwiftData

/// Writes a checklist item together with its icon, inside a store transaction.
/// The task editor, quick commands and AI plans all save items through here.
nonisolated struct ChecklistItemWriter {
    struct Values {
        var title: String
        var isCompleted = false
        var iconName = ChecklistVisualSanitizer.defaultIcon
        var colorHex = ChecklistVisualSanitizer.defaultColor
        var sortOrder: Double
    }

    let context: ModelContext
    let deviceID: String
    let now: Date

    @discardableResult
    func insert(_ values: Values, id: UUID = UUID(), taskID: UUID) -> ChecklistItem {
        let item = ChecklistItem(
            taskID: taskID,
            title: values.title,
            isCompleted: values.isCompleted,
            sortOrder: values.sortOrder,
            deviceID: deviceID
        )
        item.id = id
        item.createdAt = now
        item.updatedAt = now
        item.completedAt = values.isCompleted ? now : nil
        context.insert(item)
        insertVisual(values, itemID: id)
        return item
    }

    /// Leaves an unchanged item or icon alone, so it keeps losing to newer
    /// edits from other devices.
    func update(_ item: ChecklistItem, visual: ChecklistItemVisual?, to values: Values) {
        let changesCompletion = item.isCompleted != values.isCompleted
        if changesCompletion || item.title != values.title || item.sortOrder != values.sortOrder
            || item.deletedAt != nil
        {
            if changesCompletion {
                item.completedAt = values.isCompleted ? now : nil
                item.sortOrderBeforeCompletion = values.isCompleted ? values.sortOrder : nil
            }
            item.title = values.title
            item.isCompleted = values.isCompleted
            item.sortOrder = values.sortOrder
            item.deletedAt = nil
            item.markMutated(at: now, deviceID: deviceID)
        }

        guard let visual else {
            // The icon may not have synced yet and must not lose to the default.
            if ChecklistVisualSanitizer.isDefault(iconName: values.iconName, colorHex: values.colorHex) == false {
                insertVisual(values, itemID: item.id)
            }
            return
        }
        let changesVisual = ChecklistVisualSanitizer.sanitizedIcon(visual.iconName) != values.iconName
            || ChecklistVisualSanitizer.sanitizedColor(visual.colorHex) != values.colorHex
        guard changesVisual || visual.deletedAt != nil else { return }
        if changesVisual {
            visual.iconName = values.iconName
            visual.colorHex = values.colorHex
            visual.userEditedAt = now
            visual.suggestionTitleSnapshot = nil
            visual.suggestionModelID = nil
            visual.suggestionGeneratedAt = nil
        }
        visual.deletedAt = nil
        visual.markMutated(at: now, deviceID: deviceID)
    }

    func delete(_ item: ChecklistItem, visual: ChecklistItemVisual?) {
        item.deletedAt = now
        item.markMutated(at: now, deviceID: deviceID)
        visual?.deletedAt = now
        visual?.markMutated(at: now, deviceID: deviceID)
    }

    /// An icon that differs from the default was chosen, so AI must not replace it.
    private func insertVisual(_ values: Values, itemID: UUID) {
        let isDefault = ChecklistVisualSanitizer.isDefault(iconName: values.iconName, colorHex: values.colorHex)
        let visual = ChecklistItemVisual(
            checklistItemID: itemID,
            iconName: values.iconName,
            colorHex: values.colorHex,
            userEditedAt: isDefault ? nil : now,
            deviceID: deviceID
        )
        visual.createdAt = now
        visual.updatedAt = now
        context.insert(visual)
    }
}
