import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct ChecklistItemWriterTests {
    /// Saving a default in its place would outrank the icon once it syncs.
    @Test
    func savingATaskLeavesAnUnsyncedIconAlone() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Checklist owner", parentID: nil)
        context.insert(ChecklistItem(taskID: task.id, title: "Item", isCompleted: false, sortOrder: 0, deviceID: "other"))
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)

        try store.editTask(task.id) { $0.checklistItems[0].title = "Renamed" }

        #expect(store.checklistItems(for: task.id).map(\.title) == ["Renamed"])
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItemVisual>()).isEmpty)
    }
}
