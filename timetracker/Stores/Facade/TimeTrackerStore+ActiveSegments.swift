import Foundation
import SwiftData

extension TimeTrackerStore {
    func refreshExistingTaskIDs() throws {
        guard let modelContext else { return }
        var descriptor = FetchDescriptor<TaskNode>()
        descriptor.propertiesToFetch = [\.id]
        ledgerDomainStore.existingTaskIDs = try TimeSession.readableTaskIDs(
            storedTaskIDs: modelContext.fetch(descriptor).map(\.id)
        )
    }

    /// Publishes the running timers whose task and session have synced. The
    /// others stay stored and appear once their parents arrive.
    func refreshActiveSegments() throws {
        // Another writer may have added a task together with the record.
        if ledgerDomainStore.segmentIDsByTaskID.keys.contains(where: {
            ledgerDomainStore.existingTaskIDs.contains($0) == false
        }) {
            try refreshExistingTaskIDs()
        }
        let segments = ledgerDomainStore.activeSegments.filter { isReadableLedgerSegment($0) }
        // An equal array would still update every page that reads it.
        if activeSegments != segments { activeSegments = segments }
    }

    func isReadableLedgerSegment(_ segment: TimeSegment) -> Bool {
        ledgerDomainStore.segmentSnapshotByID[segment.id].map(ledgerDomainStore.isReadable) ?? false
    }
}
