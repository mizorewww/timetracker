import Foundation
import SwiftData
import Testing
@testable import timetracker
import UIKit

@Suite(.serialized)
@MainActor
struct StoreScopedInboxCommandCoordinatorTests {
    @Test
    func routingToChecklistCreatesTheItemAndRemovesTheInboxRow() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Errands", parentID: nil)
        try context.save()
        let inbox = coordinator(context.container)
        _ = try inbox.add(title: "Buy stamps")
        let item = try #require(try openItems(context.container).first)

        _ = try inbox.route(
            baseline: InboxManualRouteBaseline(item: item),
            destination: .checklist(taskID: task.id)
        )

        #expect(try openItems(context.container).isEmpty)
        let checklist = try ModelContext(context.container)
            .fetch(FetchDescriptor<ChecklistItem>())
            .filter { $0.deletedAt == nil }
        #expect(checklist.map(\.title) == ["Buy stamps"])
        #expect(checklist.first?.taskID == task.id)
    }

    @Test
    func routingToChildTaskCreatesItUnderTheParent() throws {
        let context = try makeTestContext()
        let parent = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Home", parentID: nil)
        try context.save()
        let inbox = coordinator(context.container)
        _ = try inbox.add(title: "Fix the shelf")
        let item = try #require(try openItems(context.container).first)

        _ = try inbox.route(
            baseline: InboxManualRouteBaseline(item: item),
            destination: .childTask(parentTaskID: parent.id)
        )

        let tasks = try ModelContext(context.container).fetch(FetchDescriptor<TaskNode>())
        let child = try #require(tasks.first { $0.title == "Fix the shelf" })
        #expect(child.parentID == parent.id)
        #expect(try openItems(context.container).isEmpty)
    }

    @Test
    func anItemBecomesATaskOutsideAllCategories() throws {
        let context = try makeTestContext()
        let inbox = coordinator(context.container)
        _ = try inbox.add(title: "First task")
        let item = try #require(try openItems(context.container).first)

        let outcome = try inbox.route(baseline: InboxManualRouteBaseline(item: item), destination: nil)

        let repository = SwiftDataTaskRepository(context: ModelContext(context.container), deviceID: "test")
        let task = try #require(try repository.allNodes().first { $0.id == outcome.taskID })
        #expect(task.title == "First task")
        #expect(task.parentID == nil)
        #expect(try repository.categoryID(forRootTaskID: task.id) == nil)
        #expect(try openItems(context.container).isEmpty)
    }

    @Test
    func routingAnItemDeletedElsewhereFails() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Errands", parentID: nil)
        let scene = coordinator(context.container)
        _ = try scene.add(title: "Stale")
        let item = try #require(try openItems(context.container).first)
        let baseline = InboxManualRouteBaseline(item: item)
        _ = try coordinator(context.container).delete(itemID: item.id)

        #expect(throws: StoreScopedInboxMutationError.inboxChanged) {
            try scene.route(baseline: baseline, destination: .checklist(taskID: task.id))
        }
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItem>()).isEmpty)
    }

    @Test
    func editsPersistThroughTheCoordinator() throws {
        let context = try makeTestContext()
        let inbox = coordinator(context.container)
        _ = try inbox.add(title: "A")
        _ = try inbox.add(title: "B")
        let items = try openItems(context.container)
        let a = try #require(items.first { $0.title == "A" })
        let b = try #require(items.first { $0.title == "B" })

        _ = try inbox.reorder(orderedItemIDs: [b.id, a.id])
        #expect(try openItems(context.container).map(\.id) == [b.id, a.id])
        _ = try inbox.updateTitle(itemID: a.id, title: "A renamed")
        _ = try inbox.setCompleted(itemID: b.id, isCompleted: true)
        _ = try inbox.delete(itemID: a.id)

        let rows = try ModelContext(context.container).fetch(FetchDescriptor<InboxItem>())
        #expect(rows.first { $0.id == a.id }?.title == "A renamed")
        #expect(rows.first { $0.id == a.id }?.deletedAt != nil)
        #expect(rows.first { $0.id == b.id }?.isCompleted == true)
    }

    @Test
    func routingToCategoryCreatesARootTaskAssignedToThatCategory() throws {
        let context = try makeTestContext()
        let category = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createCategory(title: "Engineering", colorHex: "1677FF", iconName: "hammer")
        try context.save()
        let inbox = coordinator(context.container)

        _ = try inbox.add(title: "Ship release")
        let routeItem = try #require(try openItems(context.container).first)
        _ = try inbox.route(
            baseline: InboxManualRouteBaseline(item: routeItem),
            destination: .category(categoryID: category.id)
        )
        let createdRoot = try #require(
            try ModelContext(context.container)
                .fetch(FetchDescriptor<TaskNode>())
                .first { $0.title == "Ship release" }
        )
        #expect(createdRoot.parentID == nil)
        let assignments = try ModelContext(context.container)
            .fetch(FetchDescriptor<TaskCategoryAssignment>())
            .logicalWinners(by: \.taskID)
        #expect(assignments[createdRoot.id]?.categoryID == category.id)
    }

    /// A caret in the title is not an edit.
    @Test
    func leavingAnUntouchedTitleKeepsARenameFromElsewhere() throws {
        var renames: [String] = []
        let id = UUID()
        func content(_ title: String) -> ChecklistRowView.Content {
            ChecklistRowView.Content(
                id: id, title: title, isCompleted: false, placeholder: "",
                onRename: { renames.append($0) }, onToggle: {}
            )
        }
        let window = try showInWindow(UIViewController())
        defer { window.isHidden = true }
        let row = ChecklistRowView()
        window.rootViewController?.view.addSubview(row)
        row.configure(content("Before"))
        row.beginEditing()
        #expect(row.firstDescendant(FormTextView.self)?.isFirstResponder == true)

        row.configure(content("Renamed elsewhere"))
        window.endEditing(true)

        #expect(renames.isEmpty)
        #expect(row.firstDescendant(FormTextView.self)?.text == "Renamed elsewhere")
    }

    private func coordinator(_ container: ModelContainer) -> StoreScopedInboxCommandCoordinator {
        StoreScopedInboxCommandCoordinator(session: StoreMutationSession(container: container))
    }

    private func openItems(_ container: ModelContainer) throws -> [InboxItem] {
        try ModelContext(container)
            .fetch(FetchDescriptor<InboxItem>())
            .filter { $0.deletedAt == nil && $0.isCompleted == false }
            .sorted { $0.sortOrder < $1.sortOrder }
    }
}
