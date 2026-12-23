import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
struct PreferenceCommandTests {
    @Test @MainActor
    func writtenValuesAreReadBack() throws {
        let context = try makeTestContext()
        let taskID = UUID()
        try StoreScopedPreferenceCommandCoordinator(session: .testHarness(context.container)).set([
            (.allowParallelTimers, false),
            (.quickStartTaskIDs, [taskID]),
            (.todayHeatmapPeriod, ActivityHeatmapPeriod.standard),
            (.llmTaskPlanInstructions, "Plan small steps"),
        ])

        let preferences = try AppPreferences(syncedPreferences: context.fetch(FetchDescriptor<SyncedPreference>()))
        #expect(preferences.allowParallelTimers == false)
        #expect(preferences.quickStartTaskIDs == [taskID])
        #expect(preferences.llmTaskPlanInstructions == "Plan small steps")
    }

    /// The endpoint syncs, the key stays on its device.
    @Test @MainActor
    func theAPIKeyIsNotUsedForAServerChosenOnAnotherDevice() throws {
        let context = try makeTestContext()
        let store = TimeTrackerStore(
            llmCredentialStore: InMemoryCredentialStore(
                LLMCredential(apiKey: "secret", endpoint: "https://api.example.com/v1")
            ),
            writeAuthorization: .isolatedTestHarness
        )
        try store.configureIfNeeded(context: context)
        let otherDevice = StoreScopedPreferenceCommandCoordinator(session: .testHarness(context.container))

        try otherDevice.set([(.llmEndpoint, "https://api.example.com/v2")])
        try store.refreshPreferenceDomain()
        #expect(store.preferences.llmAPIKey == "secret")

        try otherDevice.set([(.llmEndpoint, "https://other.example.com/v1")])
        try store.refreshPreferenceDomain()
        #expect(store.preferences.llmAPIKey.isEmpty)
    }

    /// Another device may run a newer app that knows more values.
    @Test @MainActor
    func unknownStoredValuesFallBackToTheDefaults() {
        let values: [(AppPreferenceKey, String)] = [
            (.todayHeatmapPeriod, "\"futurePeriod\""),
            (.allowParallelTimers, "\"yes\""),
            (.llmTaskPlanInstructions, "\"  \""),
        ]
        let preferences = AppPreferences(syncedPreferences: values.map { key, json in
            SyncedPreference(key: key.rawValue, valueJSON: json, deviceID: "other")
        })
        #expect(preferences == .defaults)
    }

    @Test @MainActor
    func settingLogicalKeySupersedesActiveAndDeletedPhysicalSiblings() throws {
        let base = Date(timeIntervalSinceReferenceDate: 250_000)
        let mutationDate = base.addingTimeInterval(100)
        let key = AppPreferenceKey.llmSelectedModel

        for reverseInsertionOrder in [false, true] {
            let context = try makeTestContext()
            let activeWinner = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode("model-a"),
                deviceID: "cloud-a"
            )
            activeWinner.createdAt = base
            activeWinner.updatedAt = base.addingTimeInterval(20)
            let activeSibling = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode("model-b"),
                deviceID: "cloud-b"
            )
            activeSibling.createdAt = base.addingTimeInterval(10)
            activeSibling.updatedAt = base.addingTimeInterval(10)
            let deletedSibling = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode("model-c"),
                deviceID: "cloud-c"
            )
            deletedSibling.createdAt = base.addingTimeInterval(30)
            deletedSibling.updatedAt = base.addingTimeInterval(30)
            deletedSibling.deletedAt = base.addingTimeInterval(30)

            let rows = [activeWinner, activeSibling, deletedSibling]
            let insertionOrder = reverseInsertionOrder ? Array(rows.reversed()) : rows
            for row in insertionOrder {
                context.insert(row)
            }
            try context.save()

            try StoreScopedPreferenceCommandCoordinator(
                session: .testHarness(context.container), nowProvider: { mutationDate }
            ).set([(key, "model-new")])

            let stored = try ModelContext(context.container).fetch(FetchDescriptor<SyncedPreference>())
            let winner = try #require(SyncedPreferenceService.latestByKey(stored)[key.rawValue])
            #expect(winner.deletedAt == nil)
            #expect(try winner.valueJSON == PreferenceJSON.encode("model-new"))
            #expect(winner.updatedAt == mutationDate)
            #expect(stored.filter { $0 !== winner }.allSatisfy {
                $0.deletedAt == mutationDate.addingTimeInterval(-1) &&
                    $0.updatedAt == mutationDate.addingTimeInterval(-1)
            })
        }
    }
}
