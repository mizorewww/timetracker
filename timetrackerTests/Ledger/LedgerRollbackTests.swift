import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
struct LedgerRollbackTests {
    @Test @MainActor
    func failedSessionStopRollsBackEverySegmentAndSessionMutation() throws {
        let storeDirectory = try makeStoreDirectory()
        let storeURL = storeDirectory.appending(path: "session-stop.store")
        let schema = TimeTrackerModelRegistry.currentSchema
        let taskID = UUID()
        let sessionID = UUID()
        let segmentIDs = [UUID(), UUID()]
        let originalMutationID = UUID()
        let start = Date(timeIntervalSinceReferenceDate: 5_000_000)
        let mutationDate = start.addingTimeInterval(600)
        try initializeWritableStore(at: storeURL, schema: schema) { context in
            let task = TaskNode(title: "Atomic stop", parentID: nil, deviceID: "seed-device")
            task.id = taskID
            let session = TimeSession(
                taskID: taskID,
                source: .timer,
                deviceID: "remote-session-device",
                startedAt: start,
                titleSnapshot: task.title
            )
            session.id = sessionID
            session.updatedAt = start
            session.clientMutationID = originalMutationID
            context.insert(task)
            context.insert(session)
            for (index, segmentID) in segmentIDs.enumerated() {
                let segment = TimeSegment(
                    sessionID: sessionID,
                    taskID: taskID,
                    source: .timer,
                    deviceID: "remote-segment-device",
                    startedAt: start.addingTimeInterval(Double(index * 60))
                )
                segment.id = segmentID
                segment.updatedAt = start
                context.insert(segment)
            }
        }

        try autoreleasepool {
            let context = try ModelContext(makeReadOnlyContainer(at: storeURL, schema: schema))
            let repository = SwiftDataTimeTrackingRepository(
                context: context,
                deviceID: "local-device",
                nowProvider: { mutationDate }
            )
            do {
                try context.performAtomicMutation(author: .localMutation) {
                    try repository.stopSession(sessionID: sessionID)
                }
                Issue.record("Expected the read-only store to reject the session stop")
            } catch {
                // The concrete SwiftData save error is intentionally not part of the repository API.
            }

            let session = try #require(
                try context.fetch(FetchDescriptor<TimeSession>()).first { $0.id == sessionID }
            )
            let segments = try context.fetch(FetchDescriptor<TimeSegment>())
                .filter { segmentIDs.contains($0.id) }
            #expect(session.endedAt == nil)
            #expect(session.updatedAt == start)
            #expect(session.deviceID == "remote-session-device")
            #expect(session.clientMutationID == originalMutationID)
            #expect(segments.count == segmentIDs.count)
            #expect(segments.allSatisfy { $0.endedAt == nil })
            #expect(segments.allSatisfy { $0.updatedAt == start })
            #expect(segments.allSatisfy { $0.deviceID == "remote-segment-device" })
        }
    }
}
