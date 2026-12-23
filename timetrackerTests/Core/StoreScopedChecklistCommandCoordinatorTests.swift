import Foundation
import OpenAI
import SwiftData
import Synchronization
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedChecklistCommandCoordinatorTests {
    @Test
    func staleSceneCannotResurrectADeletedChecklistItem() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Checklist owner")
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        try store.addChecklistItem(taskID: task.id, title: "Delete elsewhere")
        let staleItem = try #require(store.checklistItems(for: task.id).first)

        try StoreMutationSession.testHarness(context.container).withFreshMutationContext {
            try ChecklistDraftService().save(drafts: [], taskID: task.id, context: $0, deviceID: "sibling")
        }

        let error = #expect(throws: (any Error).self) {
            try store.toggleChecklistItem(staleItem)
        }
        #expect(error?.localizedDescription == AppStrings.localized("checklist.error.unavailable"))
        #expect(store.checklistItems(for: task.id).isEmpty)
        let persisted = try ModelContext(context.container)
            .fetch(FetchDescriptor<ChecklistItem>())
        #expect(persisted.count == 1)
        #expect(persisted.first?.deletedAt != nil)
    }

    /// Saving a default in its place would outrank the icon once it syncs.
    @Test
    func savingATaskLeavesAnUnsyncedIconAlone() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Checklist owner")
        context.insert(ChecklistItem(taskID: task.id, title: "Item", isCompleted: false, sortOrder: 0, deviceID: "other"))
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)

        var draft = try store.editorDraft(for: #require(store.task(for: task.id)))
        draft.checklistItems[0].title = "Renamed"
        guard case .saved = store.saveTaskDraftResult(draft) else {
            Issue.record("The checklist could not be saved")
            return
        }

        #expect(store.checklistItems(for: task.id).map(\.title) == ["Renamed"])
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItemVisual>()).isEmpty)
    }

    @Test
    func siblingTaskTombstonePreventsQuickAddFromCreatingOrphans() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Delete before add")
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)

        let siblingContext = ModelContext(context.container)
        let siblingTask = try #require(
            try siblingContext.fetch(FetchDescriptor<TaskNode>())
                .first { $0.id == task.id }
        )
        let tombstonedAt = siblingTask.updatedAt.addingTimeInterval(1)
        siblingTask.deletedAt = tombstonedAt
        siblingTask.updatedAt = tombstonedAt
        siblingTask.deviceID = "sibling"
        siblingTask.clientMutationID = UUID()
        try siblingContext.save()

        let error = #expect(throws: (any Error).self) {
            try store.addChecklistItem(taskID: task.id, title: "Must not orphan")
        }
        #expect(error?.localizedDescription == AppStrings.localized("systemAction.error.taskNotFound"))
        let freshContext = ModelContext(context.container)
        #expect(try freshContext.fetch(FetchDescriptor<ChecklistItem>()).isEmpty)
        #expect(try freshContext.fetch(FetchDescriptor<ChecklistItemVisual>()).isEmpty)
    }

    @Test
    func consecutiveSceneAddsUseFreshCanonicalOrdering() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Ordered")
        let firstScene = coordinator(container: context.container, deviceID: "first")
        let secondScene = coordinator(container: context.container, deviceID: "second")

        _ = try firstScene.add(taskID: task.id, title: "First")
        _ = try secondScene.add(taskID: task.id, title: "Second")

        let items = try visibleItems(in: context.container)
            .sorted { $0.sortOrder < $1.sortOrder }
        #expect(items.map(\.title) == ["First", "Second"])
        #expect(Set(items.map(\.sortOrder)).count == 2)
        #expect(items[1].sortOrder > items[0].sortOrder)
    }

    @Test
    func mutationOutcomeUsesTheCanonicalParentChain() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let oldParent = try repository.createTask(
            title: "Old parent",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let newParent = try repository.createTask(
            title: "New parent",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        let child = try repository.createTask(
            title: "Child",
            parentID: oldParent.id,
            colorHex: nil,
            iconName: nil
        )
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        var draft = try store.editorDraft(for: #require(store.task(for: child.id)))
        draft.parentID = newParent.id
        _ = try StoreScopedTaskLifecycleCommandCoordinator(
            session: .testHarness(context.container),
            deviceID: "sibling"
        ).save(draft: draft, sanitizedTitle: draft.title)

        let outcome = try coordinator(
            container: context.container,
            deviceID: "checklist"
        ).add(taskID: child.id, title: "Fresh hierarchy")

        #expect(outcome.affectedAncestorIDs == [newParent.id])
        #expect(outcome.affectedAncestorIDs.contains(oldParent.id) == false)
    }

    @Test
    func staleVisualSuggestionCannotOverwriteAManualVisualFromAnotherScene() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        let writer = coordinator(container: context.container, deviceID: "writer")
        _ = try writer.add(taskID: task.id, title: "Prepare deck")

        let item = try #require(try visibleItems(in: context.container).first)
        let visual = try #require(
            try ModelContext(context.container)
                .fetch(FetchDescriptor<ChecklistItemVisual>())
                .first(where: { $0.checklistItemID == item.id })
        )
        let baseline = ChecklistVisualSuggestionBaseline(
            item: item,
            visual: visual,
            normalizedTitle: ChecklistVisualSuggestionPolicy.normalizedTitle(item.title)
        )

        let siblingContext = ModelContext(context.container)
        let siblingVisual = try #require(
            try siblingContext.fetch(FetchDescriptor<ChecklistItemVisual>())
                .first(where: { $0.id == visual.id })
        )
        siblingVisual.iconName = "paintbrush"
        siblingVisual.colorHex = "EF4444"
        siblingVisual.userEditedAt = Date(timeIntervalSinceReferenceDate: 1000)
        siblingVisual.suggestionTitleSnapshot = item.title
        siblingVisual.suggestionModelID = "manual"
        siblingVisual.suggestionGeneratedAt = nil
        siblingVisual.updatedAt = siblingVisual.userEditedAt ?? siblingVisual.updatedAt
        siblingVisual.clientMutationID = UUID()
        try siblingContext.save()

        let outcome = try writer.applyVisualSuggestion(
            baseline: baseline,
            result: LLMChecklistVisualSuggestionResult(
                iconName: "book",
                colorHex: "16A34A",
                modelID: "test-model"
            )
        )

        #expect(outcome.didMutate == false)
        let persisted = try #require(
            try ModelContext(context.container)
                .fetch(FetchDescriptor<ChecklistItemVisual>())
                .first(where: { $0.id == visual.id })
        )
        #expect(persisted.iconName == "paintbrush")
        #expect(persisted.colorHex == "EF4444")
        #expect(persisted.userEditedAt != nil)
    }

    @Test
    func freshVisualSuggestionAppliesOnlyAgainstItsCapturedRevision() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        let writer = coordinator(container: context.container, deviceID: "writer")
        _ = try writer.add(taskID: task.id, title: "Prepare deck")

        let item = try #require(try visibleItems(in: context.container).first)
        let visual = try #require(
            try ModelContext(context.container)
                .fetch(FetchDescriptor<ChecklistItemVisual>())
                .first(where: { $0.checklistItemID == item.id })
        )
        let baseline = ChecklistVisualSuggestionBaseline(
            item: item,
            visual: visual,
            normalizedTitle: ChecklistVisualSuggestionPolicy.normalizedTitle(item.title)
        )

        let outcome = try writer.applyVisualSuggestion(
            baseline: baseline,
            result: LLMChecklistVisualSuggestionResult(
                iconName: "book",
                colorHex: "16A34A",
                modelID: "test-model"
            )
        )

        #expect(outcome.didMutate)
        let persisted = try #require(
            try ModelContext(context.container)
                .fetch(FetchDescriptor<ChecklistItemVisual>())
                .first(where: { $0.id == visual.id })
        )
        #expect(persisted.iconName == "book")
        #expect(persisted.colorHex == "16A34A")
        #expect(persisted.userEditedAt == nil)
        #expect(persisted.suggestionModelID == "test-model")
    }

    /// An icon chosen on another device must not lose to a suggestion.
    @Test
    func noIconIsSuggestedBeforeTheStoredOneHasSynced() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        let item = ChecklistItem(taskID: task.id, title: "Item", isCompleted: false, sortOrder: 0, deviceID: "other")
        context.insert(item)
        try context.save()

        let outcome = try coordinator(container: context.container, deviceID: "writer").applyVisualSuggestion(
            baseline: ChecklistVisualSuggestionBaseline(item: item, visual: nil, normalizedTitle: "Item"),
            result: LLMChecklistVisualSuggestionResult(iconName: "book", colorHex: "16A34A", modelID: "test-model")
        )

        #expect(outcome.didMutate == false)
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItemVisual>()).isEmpty)
    }

    /// Each request is paid for.
    @Test
    func aSuggestionThatCannotBeSavedIsNotRequestedAgainAtOnce() async throws {
        let storeURL = try makeStoreDirectory().appending(path: "suggestion.store")
        let schema = TimeTrackerModelRegistry.currentSchema
        try initializeWritableStore(at: storeURL, schema: schema) { context in
            let task = TaskNode(title: "Visual owner", parentID: nil, deviceID: "seed")
            context.insert(task)
            ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
                .insert(.init(title: "Item", sortOrder: 0), taskID: task.id)
        }
        let requests = Mutex(0)
        let store = TimeTrackerStore(
            llmCredentialStore: InMemoryCredentialStore(nil),
            checklistVisualSuggestionService: LLMChecklistVisualSuggestionService { _, _ in
                requests.withLock { $0 += 1 }
                let body = #"""
                {"id":"r","object":"chat.completion","created":0,"model":"model",\#
                "choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant",\#
                "content":"{\"iconName\":\"book\",\"colorHex\":\"16A34A\"}"}}]}
                """#
                return try JSONDecoder().decode(ChatResult.self, from: Data(body.utf8))
            },
            writeAuthorization: .isolatedTestHarness
        )
        try store.configureRepositoriesIfNeeded(context: ModelContext(makeReadOnlyContainer(at: storeURL, schema: schema)))
        try store.refresh()
        store.preferences.llmEndpoint = "https://example.test/v1"
        store.preferences.llmAPIKey = "key"
        store.preferences.llmAvailableModelIDs = ["model"]
        store.preferences.llmSelectedModel = "model"
        store.preferences.llmAutomaticSuggestionsEnabled = true

        store.autoSuggestChecklistVisualsIfNeeded()
        let lifecycle = store.checklistVisualSuggestionLifecycle
        #expect(await eventually { requests.withLock { $0 } == 1 && lifecycle.inFlightIDs.isEmpty })

        // Nothing waits to be sent, and asking again changes that no more.
        store.autoSuggestChecklistVisualsIfNeeded()
        #expect(lifecycle.debounceTasksByItemID.isEmpty)
    }

    private func makeTask(in context: ModelContext, title: String) throws -> TaskNode {
        try SwiftDataTaskRepository(context: context, deviceID: "seed").createTask(
            title: title,
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
    }

    private func coordinator(
        container: ModelContainer,
        deviceID: String
    ) -> StoreScopedChecklistCommandCoordinator {
        StoreScopedChecklistCommandCoordinator(
            session: .testHarness(container),
            deviceID: deviceID
        )
    }

    private func visibleItems(in container: ModelContainer) throws -> [ChecklistItem] {
        try ModelContext(container)
            .fetch(FetchDescriptor<ChecklistItem>())
            .visibleDeduplicatedByID()
    }
}
