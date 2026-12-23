import Foundation
import SwiftData
import Synchronization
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
    func routingAnItemDeletedElsewhereFails() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Errands", parentID: nil)
        let scene = coordinator(context.container)
        _ = try scene.add(title: "Stale")
        let item = try #require(try openItems(context.container).first)
        let baseline = InboxManualRouteBaseline(item: item)
        _ = try coordinator(context.container, deviceID: "sibling").delete(itemID: item.id)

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
        _ = try inbox.updateTitle(itemID: a.id, title: "A renamed")
        _ = try inbox.toggle(itemID: b.id)
        _ = try inbox.delete(itemID: a.id)

        let rows = try ModelContext(context.container).fetch(FetchDescriptor<InboxItem>())
        #expect(rows.first { $0.id == a.id }?.title == "A renamed")
        #expect(rows.first { $0.id == a.id }?.deletedAt != nil)
        #expect(rows.first { $0.id == b.id }?.isCompleted == true)
    }

    @Test
    func applyingInboxSuggestionCreatesChecklistWithVisualAndRemovesInboxItem() throws {
        let context = try makeTestContext()
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: "test")
        let task = try taskRepository.createTask(title: "Design", parentID: nil, colorHex: "1677FF", iconName: "paintbrush")
        let inboxItem = InboxItem(title: "Polish empty state", deviceID: "test")
        let suggestion = InboxSuggestion(
            item: inboxItem,
            destination: .checklist(taskID: task.id),
            reason: "Same design project",
            iconName: "paintbrush",
            colorHex: "1677FF",
            modelID: "gpt-test",
            deviceID: "test"
        )
        context.insert(inboxItem)
        context.insert(suggestion)
        try context.save()

        _ = try StoreScopedInboxCommandCoordinator(
            session: .testHarness(context.container),
            deviceID: "test"
        ).applySuggestion(
            baseline: InboxSuggestionApplyBaseline(item: inboxItem, suggestion: suggestion)
        )

        let freshContext = ModelContext(context.container)
        let checklistItems = try freshContext.fetch(FetchDescriptor<ChecklistItem>())
        let visuals = try freshContext.fetch(FetchDescriptor<ChecklistItemVisual>())
        let inboxItems = try freshContext.fetch(FetchDescriptor<InboxItem>())
        let suggestions = try freshContext.fetch(FetchDescriptor<InboxSuggestion>())
        #expect(checklistItems.map(\.title) == ["Polish empty state"])
        #expect(checklistItems.first?.taskID == task.id)
        #expect(visuals.map(\.iconName) == ["paintbrush"])
        #expect(visuals.map(\.colorHex) == ["1677FF"])
        #expect(visuals.map(\.suggestionTitleSnapshot) == ["Polish empty state"])
        #expect(visuals.map(\.suggestionModelID) == ["gpt-test"])
        #expect(inboxItems.allSatisfy { $0.deletedAt != nil })
        #expect(suggestions.allSatisfy { $0.deletedAt != nil })
    }

    @Test
    func routingToCategoryAndDiscardingOrDroppingStaleSuggestions() throws {
        let context = try makeTestContext()
        let category = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createCategory(title: "Engineering", colorHex: "1677FF", iconName: "hammer")
        try context.save()
        let inbox = coordinator(context.container)

        // 1. Route to Category creates a root task assigned to that category.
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
            .logicalWinnersByTaskID()
        #expect(assignments[createdRoot.id]?.categoryID == category.id)

        // 2. Stale generated suggestion (for an earlier title) is dropped without mutating.
        _ = try inbox.add(title: "Write docs")
        let suggestionItem = try #require(try openItems(context.container).first)
        let staleOutcome = try inbox.storeGeneratedSuggestion(
            itemID: suggestionItem.id,
            requestedRevisionID: UUID(),
            result: LLMInboxSuggestionResult(
                destination: .category(categoryID: category.id),
                reason: "Fits engineering",
                iconName: "doc.text",
                colorHex: "1677FF",
                modelID: "model"
            )
        )
        #expect(staleOutcome == false)

        // 3. Matching suggestion stores, and discardSuggestion tombstones it and records dismissal.
        let storedOutcome = try inbox.storeGeneratedSuggestion(
            itemID: suggestionItem.id,
            requestedRevisionID: suggestionItem.suggestionRevisionID,
            result: LLMInboxSuggestionResult(
                destination: .category(categoryID: category.id),
                reason: "Fits engineering",
                iconName: "doc.text",
                colorHex: "1677FF",
                modelID: "model"
            )
        )
        #expect(storedOutcome)

        let discardOutcome = try inbox.discardSuggestion(itemID: suggestionItem.id)
        #expect(discardOutcome)
        let freshContext = ModelContext(context.container)
        let updatedItem = try #require(
            try freshContext.fetch(FetchDescriptor<InboxItem>())
                .first { $0.id == suggestionItem.id }
        )
        #expect(updatedItem.acceptsSuggestion == false)
        let activeSuggestions = try freshContext.fetch(FetchDescriptor<InboxSuggestion>())
            .filter { $0.deletedAt == nil }
        #expect(activeSuggestions.isEmpty)
    }

    @Test
    func renamingOffersANewSuggestionAfterADismissal() throws {
        let context = try makeTestContext()
        let inbox = coordinator(context.container)
        _ = try inbox.add(title: "Vague")
        let item = try #require(try openItems(context.container).first)
        _ = try inbox.discardSuggestion(itemID: item.id)
        #expect(try openItems(context.container).first?.acceptsSuggestion == false)

        _ = try inbox.updateTitle(itemID: item.id, title: "Clear")

        #expect(try openItems(context.container).first?.acceptsSuggestion == true)
    }

    @Test
    func editsWinOverADeviceWhoseClockRunsAhead() throws {
        let context = try makeTestContext()
        let item = InboxItem(title: "From the future", deviceID: "ahead")
        let future = Date(timeIntervalSinceNow: 3600)
        item.updatedAt = future
        context.insert(item)
        try context.save()

        _ = try coordinator(context.container).toggle(itemID: item.id)

        let row = try #require(try ModelContext(context.container).fetch(FetchDescriptor<InboxItem>()).first)
        #expect(row.isCompleted)
        #expect(row.updatedAt > future)
    }

    /// A caret in the title is not an edit.
    @Test
    func leavingAnUntouchedTitleKeepsARenameFromElsewhere() throws {
        var renames: [String] = []
        let id = UUID()
        func content(_ title: String) -> ChecklistRowView.Content {
            ChecklistRowView.Content(
                id: id, title: title, isCompleted: false, placeholder: "", identifierPrefix: "test",
                onRename: { renames.append($0) }, onToggle: {}
            )
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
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

    /// Queued as well, it would be asked about twice, or without end.
    @Test
    func aRetryDoesNotWaitOnceItsRequestRuns() throws {
        let context = try makeTestContext()
        context.insert(TaskNode(title: "Destination", parentID: nil, deviceID: "seed"))
        try context.save()
        let store = TimeTrackerStore(
            llmCredentialStore: InMemoryCredentialStore(nil),
            inboxSuggestionService: LLMInboxSuggestionService { _, _ in
                try await Task.sleep(for: .seconds(3600))
                throw LLMClientError.timeout
            },
            writeAuthorization: .isolatedTestHarness
        )
        try store.configureIfNeeded(context: context)
        for title in ["One", "Two", "Three", "Four"] {
            try store.addInboxItem(title: title)
        }
        store.enableTestSuggestions()
        store.autoSuggestInboxItemsIfNeeded()
        defer { store.cancelAllInboxSuggestionRequests() }
        let lifecycle = store.inboxSuggestionLifecycle
        let waiting = try #require(store.openInboxItems.first { lifecycle.inFlightIDs.contains($0.id) == false })
        let running = try #require(store.openInboxItems.first { lifecycle.inFlightIDs.contains($0.id) })

        store.retryInboxSuggestion(waiting)
        #expect(lifecycle.pendingIDs == [waiting.id])
        try store.toggleInboxItem(running)

        #expect(lifecycle.inFlightIDs.contains(waiting.id))
        #expect(lifecycle.pendingIDs.isEmpty)
    }

    /// Each request is paid for.
    @Test
    func aRenamedItemAsksForOneSuggestion() async throws {
        let requests = Mutex(0)
        let context = try makeTestContext()
        context.insert(TaskNode(title: "Destination", parentID: nil, deviceID: "seed"))
        try context.save()
        let store = TimeTrackerStore(
            llmCredentialStore: InMemoryCredentialStore(nil),
            inboxSuggestionService: LLMInboxSuggestionService { _, _ in
                requests.withLock { $0 += 1 }
                throw LLMClientError.timeout
            },
            writeAuthorization: .isolatedTestHarness
        )
        try store.configureIfNeeded(context: context)
        try store.addInboxItem(title: "Before")
        store.enableTestSuggestions()

        try store.updateInboxItemTitle(#require(store.openInboxItems.first), title: "After")

        let lifecycle = store.inboxSuggestionLifecycle
        #expect(await eventually {
            requests.withLock { $0 } > 0 && lifecycle.inFlightIDs.isEmpty && lifecycle.pendingIDs.isEmpty
        })
        #expect(requests.withLock { $0 } == 1)
    }

    private func coordinator(
        _ container: ModelContainer,
        deviceID: String = "scene"
    ) -> StoreScopedInboxCommandCoordinator {
        StoreScopedInboxCommandCoordinator(session: .testHarness(container), deviceID: deviceID)
    }

    private func openItems(_ container: ModelContainer) throws -> [InboxItem] {
        try ModelContext(container)
            .fetch(FetchDescriptor<InboxItem>())
            .filter { $0.deletedAt == nil && $0.isCompleted == false }
            .sorted { $0.sortOrder < $1.sortOrder }
    }
}
