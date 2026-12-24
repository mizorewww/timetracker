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

    @Test(arguments: [false, true])
    func aSuggestionDoesNotReplaceAnIconChosenMeanwhile(isChosenMeanwhile: Bool) throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        let item = ChecklistItemWriter(context: context, deviceID: "seed", now: Date())
            .insert(.init(title: "Prepare deck", sortOrder: 0), taskID: task.id)
        try context.save()
        let visual = try #require(context.fetch(FetchDescriptor<ChecklistItemVisual>()).first)
        let baseline = ChecklistVisualSuggestionBaseline(item: item, visual: visual)
        if isChosenMeanwhile {
            visual.iconName = "paintbrush"
            visual.userEditedAt = Date()
            visual.markMutated(at: Date(), deviceID: "other")
            try context.save()
        }

        let isStored = try StoreScopedChecklistCommandCoordinator(session: .testHarness(context.container))
            .applyVisualSuggestion(
                baseline: baseline,
                result: LLMChecklistVisualSuggestionResult(iconName: "book", colorHex: "16A34A", modelID: "test-model")
            )

        #expect(isStored != isChosenMeanwhile)
        let stored = try ModelContext(context.container).fetch(FetchDescriptor<ChecklistItemVisual>())
        #expect(stored.map(\.iconName) == [isChosenMeanwhile ? "paintbrush" : "book"])
        #expect(stored.map { $0.userEditedAt != nil } == [isChosenMeanwhile])
    }

    /// An icon chosen on another device must not lose to a suggestion.
    @Test
    func noIconIsSuggestedBeforeTheStoredOneHasSynced() throws {
        let context = try makeTestContext()
        let task = try makeTask(in: context, title: "Visual owner")
        context.insert(ChecklistItem(taskID: task.id, title: "Item", isCompleted: false, sortOrder: 0, deviceID: "other"))
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        store.enableTestSuggestions()

        store.autoSuggestChecklistVisualsIfNeeded()
        defer { store.cancelAllChecklistVisualSuggestionRequests() }

        #expect(store.checklistVisualSuggestionLifecycle.inFlightIDs.isEmpty)
    }

    /// Each request is paid for.
    @Test
    func aSuggestionThatCannotBeSavedIsNotRequestedAgainAtOnce() async throws {
        let container = try makeReadOnlyContainer { context in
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
        store.configureRepositoriesIfNeeded(context: ModelContext(container))
        try store.refresh()
        store.enableTestSuggestions()

        store.autoSuggestChecklistVisualsIfNeeded()
        let lifecycle = store.checklistVisualSuggestionLifecycle
        #expect(await eventually { requests.withLock { $0 } == 1 && lifecycle.inFlightIDs.isEmpty })

        store.autoSuggestChecklistVisualsIfNeeded()
        #expect(lifecycle.inFlightIDs.isEmpty)
    }

    private func makeTask(in context: ModelContext, title: String) throws -> TaskNode {
        try SwiftDataTaskRepository(context: context, deviceID: "seed").createTask(title: title, parentID: nil)
    }
}
