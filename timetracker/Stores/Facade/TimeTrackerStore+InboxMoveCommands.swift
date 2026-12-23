import Foundation

extension TimeTrackerStore {
    func routeInboxItem(
        baseline: InboxManualRouteBaseline,
        destination: InboxManualRouteDestination
    ) throws {
        _ = try performStoreScopedInboxMutation(
            refreshScopes: [.inbox, .tasks, .checklist],
            eventsForOutcome: { (outcome: InboxManualRouteOutcome) in outcome.events }
        ) { coordinator in
            try coordinator.route(baseline: baseline, destination: destination)
        }
        inboxSuggestionFailureByItemID[baseline.itemID] = nil
    }
}
