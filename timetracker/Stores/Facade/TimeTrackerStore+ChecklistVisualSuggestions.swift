import Foundation

struct ChecklistVisualSuggestionRequest: Equatable {
    struct Prompt: Equatable {
        let title: String
        let taskTitle: String
        let taskPath: String
        let instructions: String
        let configuration: LLMRequestConfiguration
    }

    let baseline: ChecklistVisualSuggestionBaseline
    let prompt: Prompt
}

struct ChecklistVisualSuggestionFailure {
    let prompt: ChecklistVisualSuggestionRequest.Prompt
    let attempts: Int
    let retryAfter: Date
}

extension TimeTrackerStore {
    /// Asks for icons of the checklist items without one, and drops the
    /// requests about items that changed since.
    func autoSuggestChecklistVisualsIfNeeded() {
        guard canAutoSuggestLLMSuggestions else { return }
        let requests = checklistItems.compactMap(checklistVisualSuggestionRequest)
        let requestByItemID = Dictionary(uniqueKeysWithValues: requests.map { ($0.baseline.itemID, $0) })
        checklistVisualSuggestionLifecycle.cancel { requestByItemID[$0] != $1 }

        for request in requests where checklistVisualSuggestionLifecycle.hasFreeSlot {
            let itemID = request.baseline.itemID
            guard checklistVisualSuggestionLifecycle.inFlightIDs.contains(itemID) == false else { continue }
            if let failure = checklistVisualSuggestionLifecycle.failureByItemID[itemID],
               failure.prompt == request.prompt,
               failure.attempts >= 3 || failure.retryAfter > Date()
            {
                continue
            }
            startChecklistVisualSuggestion(request)
        }
    }

    func cancelAllChecklistVisualSuggestionRequests() {
        checklistVisualSuggestionLifecycle.cancel { _, _ in true }
        checklistVisualSuggestionLifecycle.failureByItemID = [:]
    }

    private func checklistVisualSuggestionRequest(for item: ChecklistItem) -> ChecklistVisualSuggestionRequest? {
        guard let task = taskByID[item.taskID], isTaskVisible(task),
              // Every item is stored with one. A missing one has not synced
              // yet and may hold the icon the user chose.
              let visual = checklistVisual(for: item),
              ChecklistVisualSuggestionPolicy.shouldSuggest(item: item, visual: visual)
        else {
            return nil
        }
        return ChecklistVisualSuggestionRequest(
            baseline: ChecklistVisualSuggestionBaseline(item: item, visual: visual),
            prompt: .init(
                title: ChecklistVisualSuggestionPolicy.normalizedTitle(item.title),
                taskTitle: task.title,
                taskPath: path(for: task),
                instructions: preferences.llmChecklistVisualInstructions,
                configuration: preferences.llmRequestConfiguration
            )
        )
    }

    private func startChecklistVisualSuggestion(_ request: ChecklistVisualSuggestionRequest) {
        let service = checklistVisualSuggestionService
        let prompt = request.prompt
        checklistVisualSuggestionLifecycle.start(
            request,
            for: request.baseline.itemID,
            perform: {
                // The task page saves while the user types.
                try await Task.sleep(for: .milliseconds(350))
                return try await service.suggest(
                    checklistTitle: prompt.title,
                    taskTitle: prompt.taskTitle,
                    taskPath: prompt.taskPath,
                    instructions: prompt.instructions,
                    configuration: prompt.configuration
                )
            },
            completion: { [weak self] in self?.completeChecklistVisualSuggestion($0, for: request) },
            next: { [weak self] in self?.autoSuggestChecklistVisualsIfNeeded() }
        )
    }

    /// Nobody asked for the icon, so a failure is not shown. It waits and is
    /// given up in the end, or it would be paid for forever.
    private func completeChecklistVisualSuggestion(
        _ result: Result<LLMChecklistVisualSuggestionResult, Error>,
        for request: ChecklistVisualSuggestionRequest
    ) {
        do {
            let suggestion = try result.get()
            let isStored = try performStoreCommand(
                eventsForOutcome: { $0 ? [.checklistChanged] : [] },
                command: {
                    try StoreScopedChecklistCommandCoordinator(session: $0)
                        .applyVisualSuggestion(baseline: request.baseline, result: suggestion)
                }
            )
            guard isStored == false else { return }
            postponeChecklistVisualSuggestion(request)
            refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks, .checklist]))
        } catch {
            postponeChecklistVisualSuggestion(
                request, countsAttempt: (error as? URLError)?.code != .notConnectedToInternet
            )
        }
    }

    private func postponeChecklistVisualSuggestion(
        _ request: ChecklistVisualSuggestionRequest, countsAttempt: Bool = true
    ) {
        let itemID = request.baseline.itemID
        let last = checklistVisualSuggestionLifecycle.failureByItemID[itemID]
        let attempts = last?.prompt == request.prompt ? last?.attempts ?? 0 : 0
        checklistVisualSuggestionLifecycle.failureByItemID[itemID] = ChecklistVisualSuggestionFailure(
            prompt: request.prompt,
            attempts: countsAttempt ? attempts + 1 : attempts,
            retryAfter: Date().addingTimeInterval(60)
        )
    }
}
