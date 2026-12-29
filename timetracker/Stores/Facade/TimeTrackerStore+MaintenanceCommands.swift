import Foundation
import SwiftData

extension TimeTrackerStore {
    func clearAllData() throws {
        try requireMutationSession().withFreshMutationContext { context in
            try SeedData.clearAll(context: context, includesPreferences: true)
        }
        finishStoreScopedMutation(events: [.fullSync])
        selectedTaskID = nil
        openTaskPaths = [:]
    }

    func jsonExport() throws -> String {
        guard let modelContext else { throw StoreError.notConfigured }
        return try UserDataExport.encodedJSON(container: modelContext.container)
    }
}

#if DEBUG
extension TimeTrackerStore {
    func replaceWithDemoData() throws {
        try requireMutationSession().withFreshMutationContext { context in
            try SeedData.replaceWithDemoData(context: context)
        }
        finishStoreScopedMutation(events: [.fullSync])
        openTaskPaths = [:]
    }
}
#endif
