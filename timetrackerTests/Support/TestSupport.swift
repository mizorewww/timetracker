import Foundation
import SwiftData
import Testing
@testable import timetracker

@MainActor
func makeTestContext() throws -> ModelContext {
    let schema = TimeTrackerModelRegistry.currentSchema
    let configuration = ModelConfiguration(
        "TimeTrackerTests-\(UUID().uuidString)",
        schema: schema,
        isStoredInMemoryOnly: true,
        cloudKitDatabase: .none
    )
    let container = try ModelContainer(
        for: schema,
        configurations: [configuration]
    )
    return ModelContext(container)
}

@MainActor
func makeTestStore() -> TimeTrackerStore {
    TimeTrackerStore(
        writeAuthorization: .isolatedTestHarness
    )
}

extension TimeTrackerStore {
    /// Turns automatic suggestions on for this scene only. Requests go to the
    /// services the store was made with.
    func enableTestSuggestions() {
        preferences.llmEndpoint = "https://example.test/v1"
        preferences.llmAPIKey = "key"
        preferences.llmAvailableModelIDs = ["model"]
        preferences.llmSelectedModel = "model"
        preferences.llmAutomaticSuggestionsEnabled = true
    }
}

extension StoreMutationSession {
    /// A session for in-memory fixtures that never consults the developer's
    /// real write-safety state.
    static func testHarness(_ container: ModelContainer) -> StoreMutationSession {
        StoreMutationSession(container: container, writeAuthorization: .isolatedTestHarness)
    }
}

@MainActor
func setTestAllowParallelTimers(
    _ isEnabled: Bool,
    context: ModelContext
) throws {
    try StoreScopedPreferenceCommandCoordinator(session: .testHarness(context.container))
        .set([(.allowParallelTimers, isEnabled)])
}

func projectRootURL() throws -> URL {
    var current = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while current.path != "/" {
        if FileManager.default.fileExists(atPath: current.appending(path: "timetracker.xcodeproj").path) {
            return current
        }
        current.deleteLastPathComponent()
    }

    struct ProjectRootError: Error {}
    throw ProjectRootError()
}

/// Creates and seeds a disk store, then closes it so tests can reopen it
/// read-only to exercise save-failure paths.
@MainActor
func initializeWritableStore(
    at url: URL,
    schema: Schema,
    seed: (ModelContext) throws -> Void
) throws {
    let configuration = ModelConfiguration(
        "WritableTestStore-\(UUID().uuidString)",
        schema: schema,
        url: url,
        cloudKitDatabase: .none
    )
    let container = try ModelContainer(
        for: schema,
        configurations: [configuration]
    )
    let context = ModelContext(container)
    try seed(context)
    try context.save()
}

@MainActor
func makeReadOnlyContainer(at url: URL, schema: Schema) throws -> ModelContainer {
    let configuration = ModelConfiguration(
        "ReadOnlyTestStore-\(UUID().uuidString)",
        schema: schema,
        url: url,
        allowsSave: false,
        cloudKitDatabase: .none
    )
    return try ModelContainer(
        for: schema,
        configurations: [configuration]
    )
}

/// SwiftData may close SQLite sidecars asynchronously, so disk stores live in
/// unique sandbox temp directories left for operating-system cleanup.
func makeStoreDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
        path: "TimeTrackerTestStore-\(UUID().uuidString)",
        directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Yields the main actor until `condition` holds or `timeout` elapses, then
/// returns the final evaluation.
@MainActor
func eventually(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while condition() == false, ContinuousClock.now < deadline {
        await Task.yield()
    }
    return condition()
}

final class InMemoryCredentialStore: LLMCredentialStoring {
    private var credential: LLMCredential?

    init(_ credential: LLMCredential?) {
        self.credential = credential
    }

    func readCredential() throws -> LLMCredential? {
        credential
    }

    func writeCredential(_ credential: LLMCredential?) throws {
        self.credential = credential
    }
}
