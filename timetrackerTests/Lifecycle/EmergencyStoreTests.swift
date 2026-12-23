import Foundation
import SwiftData
import Testing
@testable import timetracker

@MainActor
struct EmergencyStoreTests {
    /// The in-memory emergency store is gone at the next launch, so nothing
    /// may be written to it as if it were saved.
    @Test
    func theEmergencyStoreRefusesWrites() throws {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read", parentID: nil)
        let coordinator = StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: context.container)
        )
        let mode = AppCloudSync.persistenceMode
        let error = AppCloudSync.lastError
        defer { AppCloudSync.recordMode(mode, error: error) }

        AppCloudSync.recordEmergencyInMemoryFallback(error: CocoaError(.fileReadCorruptFile))

        #expect(throws: PersistenceWriteError.self) {
            try coordinator.start(taskID: task.id)
        }
        #expect(try ModelContext(context.container).fetch(FetchDescriptor<TimeSegment>()).isEmpty)
    }
}
