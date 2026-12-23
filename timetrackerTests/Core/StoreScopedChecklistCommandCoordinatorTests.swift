import Foundation
import OpenAI
import SwiftData
import Synchronization
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedChecklistCommandCoordinatorTests {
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
    func staleVisualSuggestionCannotOverwriteAManualVisualFromAnotherScene() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        let writer = coordinator(container: context.container, deviceID: "writer")
        ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
            .insert(.init(title: "Prepare deck", sortOrder: 0), taskID: task.id)
        try context.save()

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
        ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
            .insert(.init(title: "Prepare deck", sortOrder: 0), taskID: task.id)
        try context.save()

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
        store.enableTestSuggestions()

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
