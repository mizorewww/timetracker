import Foundation

extension TimeTrackerStore {
    func routeInboxItem(
        baseline: InboxManualRouteBaseline,
        destination: InboxManualRouteDestination?
    ) throws -> InboxManualRouteOutcome {
        try performStoreScopedInboxMutation(
            refreshScopes: [.inbox, .tasks, .checklist],
            eventsForOutcome: { (outcome: InboxManualRouteOutcome) in outcome.events }
        ) { coordinator in
            try coordinator.route(baseline: baseline, destination: destination)
        }
    }

    func undoRouteInboxItem(itemID: UUID, outcome: InboxManualRouteOutcome) throws {
        try performStoreScopedInboxMutation(
            refreshScopes: [.inbox, .tasks, .checklist],
            eventsForOutcome: { _ in outcome.events }
        ) { coordinator in
            try coordinator.undoRoute(itemID: itemID, outcome: outcome)
        }
    }
}
