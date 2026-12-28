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
        try StoreScopedPreferenceCommandCoordinator(session: StoreMutationSession(container: context.container)).set([
            (.allowParallelTimers, false),
            (.quickStartTaskIDs, [taskID]),
            (.todayHeatmapPeriod, ActivityHeatmapPeriod.oneMonth),
        ])

        let preferences = try AppPreferences(syncedPreferences: context.fetch(FetchDescriptor<SyncedPreference>()))
        #expect(preferences.allowParallelTimers == false)
        #expect(preferences.quickStartTaskIDs == [taskID])
        #expect(preferences.todayHeatmapPeriod == .oneMonth)
    }

    /// Another device may run a newer app that knows more values.
    @Test @MainActor
    func unknownStoredValuesFallBackToTheDefaults() {
        let values: [(AppPreferenceKey, String)] = [
            (.todayHeatmapPeriod, "\"futurePeriod\""),
            (.allowParallelTimers, "\"yes\""),
        ]
        let preferences = AppPreferences(syncedPreferences: values.map { key, json in
            SyncedPreference(key: key.rawValue, valueJSON: json, deviceID: "other")
        })
        #expect(preferences == .defaults)
    }

    @Test @MainActor
    func settingLogicalKeySupersedesActiveAndDeletedPhysicalSiblings() throws {
        let base = Date(timeIntervalSinceReferenceDate: 250_000)
        let key = AppPreferenceKey.todayHeatmapPeriod

        for reverseInsertionOrder in [false, true] {
            let context = try makeTestContext()
            let activeWinner = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode(ActivityHeatmapPeriod.oneMonth),
                deviceID: "cloud-a"
            )
            activeWinner.createdAt = base
            activeWinner.updatedAt = base.addingTimeInterval(20)
            let activeSibling = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode(ActivityHeatmapPeriod.threeMonths),
                deviceID: "cloud-b"
            )
            activeSibling.createdAt = base.addingTimeInterval(10)
            activeSibling.updatedAt = base.addingTimeInterval(10)
            let deletedSibling = try SyncedPreference(
                key: key.rawValue,
                valueJSON: PreferenceJSON.encode(ActivityHeatmapPeriod.sixMonths),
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

            try StoreScopedPreferenceCommandCoordinator(session: StoreMutationSession(container: context.container))
                .set([(key, ActivityHeatmapPeriod.oneYear)])

            let stored = try ModelContext(context.container).fetch(FetchDescriptor<SyncedPreference>())
            let winner = try #require(stored.logicalWinners(by: \.key)[key.rawValue])
            #expect(winner.deletedAt == nil)
            #expect(try winner.valueJSON == PreferenceJSON.encode(ActivityHeatmapPeriod.oneYear))
            #expect(stored.filter { $0 !== winner }.allSatisfy {
                $0.deletedAt != nil && $0.updatedAt < winner.updatedAt
            })
        }
    }
}
