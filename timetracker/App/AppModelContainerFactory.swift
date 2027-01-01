import CoreData
import SwiftData

enum AppModelContainerFactory {
    /// The process's one container, shared by the scene and App Intents.
    static let shared: ModelContainer = {
        do {
            return try makeModelContainer()
        } catch {
            fatalError("The store did not open: \(error)")
        }
    }()

    /// Opens the first store that works: demo, then CloudKit (when enabled),
    /// then the same file without CloudKit. Tests get a store in memory.
    static func makeModelContainer() throws -> ModelContainer {
        if AppRuntimeEnvironment.isTestHost {
            return try open(
                ModelConfiguration("TimeTrackerTests", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            )
        }

        let storeURL = AppCloudSync.persistentStoreURL

        #if DEBUG
        if AppDemoDataConfiguration.usesDemoStore {
            AppCloudSync.recordMode(AppCloudSync.modeDemoData)
            return try open(
                ModelConfiguration("TimeTrackerDemo", schema: schema, url: AppDemoDataConfiguration.persistentStoreURL, cloudKitDatabase: .none)
            )
        }
        #endif

        let localConfiguration = ModelConfiguration("TimeTrackerLedger", schema: schema, url: storeURL, cloudKitDatabase: .none)
        guard AppCloudSync.isEnabled else {
            AppCloudSync.recordMode(AppCloudSync.modeLocal)
            return try open(localConfiguration)
        }

        do {
            let container = try open(
                ModelConfiguration(
                    "TimeTrackerLedger",
                    schema: schema,
                    url: storeURL,
                    cloudKitDatabase: .private(AppCloudSync.containerIdentifier)
                )
            )
            AppCloudSync.recordMode(AppCloudSync.modeICloud)
            return container
        } catch {
            AppCloudSync.recordLocalFallback(error: error)
            return try open(localConfiguration)
        }
    }

    static var schema: Schema {
        TimeTrackerModelRegistry.currentSchema
    }

    private static func open(_ configuration: ModelConfiguration) throws -> ModelContainer {
        let open = {
            try ModelContainer(
                for: schema,
                migrationPlan: TimeTrackerMigrationPlan.self,
                configurations: [configuration]
            )
        }
        do {
            return try open()
        } catch where isOfUnpublishedVersion(configuration.url) {
            try setAside(configuration.url)
            return try open()
        }
    }

    private static func isOfUnpublishedVersion(_ storeURL: URL) -> Bool {
        guard let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: storeURL) else { return false }
        return TimeTrackerMigrationPlan.schemas.allSatisfy {
            NSManagedObjectModel.makeManagedObjectModel(for: $0.models)?
                .isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) == false
        }
    }

    /// The store stays on the disk under another name.
    private static func setAside(_ storeURL: URL) throws {
        let name = "\(storeURL.lastPathComponent)-\(Int(Date.now.timeIntervalSince1970))"
        for suffix in ["-wal", "-shm", ""] {
            let file = URL(filePath: storeURL.path(percentEncoded: false) + suffix)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { continue }
            try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: name + suffix))
        }
    }
}
