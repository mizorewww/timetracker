import Foundation
import Observation
import SwiftData
import Synchronization
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedCountdownCommandCoordinatorTests {
    @Test
    func anEventIsAddedEditedAndDeleted() throws {
        let context = try makeTestContext()
        try makeCoordinator(container: context.container).add()
        let added = try #require(try allEvents(in: context.container).only)
        let editDate = Date(timeIntervalSinceReferenceDate: 500_000)
        let newDate = Date(timeIntervalSinceReferenceDate: 900_000)
        let editor = makeCoordinator(container: context.container, now: editDate)

        try editor.update(eventID: added.id, title: "  Launch day  ", date: newDate)
        #expect(throws: (any Error).self) {
            try editor.update(eventID: added.id, title: "   ", date: nil)
        }

        let edited = try #require(try allEvents(in: context.container).only)
        #expect(edited.title == "Launch day")
        #expect(edited.date == newDate)
        #expect(edited.updatedAt == editDate)

        try editor.delete(eventID: added.id)
        #expect(try allEvents(in: context.container).only?.deletedAt == editDate)
    }

    /// Today shows it below the settings it is edited in.
    @Test
    func anEditReachesThePagesThatShowTheEvent() throws {
        let context = try makeTestContext()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        try store.addCountdownEvent()
        let isTold = Mutex(false)
        withObservationTracking {
            _ = store.todaySnapshot(now: Date()).content.countdownEvents.map(\.title)
        } onChange: {
            isTold.withLock { $0 = true }
        }

        try store.updateCountdownEvent(#require(store.countdownEvents.first), title: "Renamed")

        #expect(isTold.withLock { $0 })
        #expect(store.todaySnapshot(now: Date()).content.countdownEvents.map(\.title) == ["Renamed"])
    }

    @Test
    func mutationAgainstATombstonedEventFailsAsUnavailable() throws {
        let context = try makeTestContext()
        let coordinator = makeCoordinator(container: context.container)
        try coordinator.add()
        let added = try #require(try allEvents(in: context.container).only)
        let eventID = added.id
        let tombstonedAt = Date(timeIntervalSinceReferenceDate: 500_000)

        let siblingContext = ModelContext(context.container)
        let siblingEvent = try #require(
            try siblingContext.fetch(FetchDescriptor<CountdownEvent>())
                .first { $0.id == added.id }
        )
        siblingEvent.deletedAt = tombstonedAt
        siblingEvent.updatedAt = tombstonedAt
        siblingEvent.clientMutationID = UUID()
        try siblingContext.save()

        #expect(throws: StoreScopedCountdownMutationError.eventUnavailable) {
            try coordinator.update(eventID: eventID, title: "Revive", date: nil)
        }
        #expect(throws: StoreScopedCountdownMutationError.eventUnavailable) {
            try coordinator.delete(eventID: eventID)
        }

        let persisted = try #require(try allEvents(in: context.container).only)
        #expect(persisted.deletedAt == tombstonedAt)
        #expect(persisted.title == added.title)
    }

    private func makeCoordinator(
        container: ModelContainer,
        now: Date = Date(timeIntervalSinceReferenceDate: 100_000)
    ) -> StoreScopedCountdownCommandCoordinator {
        StoreScopedCountdownCommandCoordinator(
            session: .testHarness(container),
            deviceID: "test",
            nowProvider: { now }
        )
    }

    private func allEvents(in container: ModelContainer) throws -> [CountdownEvent] {
        try ModelContext(container)
            .fetch(FetchDescriptor<CountdownEvent>())
            .deduplicatedByID()
    }
}

private extension Array {
    var only: Element? {
        count == 1 ? first : nil
    }
}
