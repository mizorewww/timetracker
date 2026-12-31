import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Other devices and later versions read what is stored now. A failure here
/// means that synced rows would get duplicates or lose values: change the code
/// back, or add a schema version and a migration.
struct PersistedFormatTests {
    private let id = UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!

    @Test
    func derivedIDsStayTheSame() {
        let derived = [
            TaskProgressIdentity.recurrenceRuleID(templateTaskID: id),
            TaskProgressIdentity.recurrenceOccurrenceID(ruleID: id, dayKey: "2026-12-24"),
            TaskProgressIdentity.generatedTaskID(ruleID: id, dayKey: "2026-12-24"),
            TaskProgressIdentity.quantityGoalID(taskID: id),
            TimerRapidRestartPolicy.replacementSegmentID(predecessorSegmentID: id),
        ]
        #expect(derived.map(\.uuidString) == [
            "F6A37019-099E-8969-82C2-DF38559D17F5",
            "F40F7102-3089-8E08-9C4D-CA7497E4AEFA",
            "B31ABEA0-47A9-8583-B686-CD8271BD1D3D",
            "C5C4798A-CDA4-8757-8E28-A3CEF6DFA8FA",
            "CC932AC3-40BC-8470-8666-ADCDD0BBAAC1",
        ])
    }

    @Test
    func storedStatesStayReadable() {
        let states = ["planned", "focusing", "shortBreak", "longBreak", "completed", "cancelled", "interrupted"]
        #expect(states.compactMap(PomodoroState.init).count == states.count)
        let sources = ["manual", "timer", "pomodoro", "shortcut", "watch", "widget", "liveActivity"]
        #expect(sources.compactMap(TimeSessionSource.init).count == sources.count)
        #expect(TaskRecurrenceCadence(rawValue: "daily") == .daily)
    }

    /// A field with another name would read as its default, without an error.
    @Test
    @MainActor
    func storedPreferencesStayReadable() {
        let plan = """
        [{"id":"\(id)","name":"Read","iconName":"book","colorHex":"34C759","focusMinutes":45,\
        "shortBreakMinutes":10,"longBreakMinutes":30,"rounds":6}]
        """
        let preferences = AppPreferences(syncedPreferences: [
            SyncedPreference(key: "PomodoroPlans", valueJSON: plan, deviceID: "test"),
            SyncedPreference(key: "AllowParallelTimers", valueJSON: "false", deviceID: "test"),
        ])
        #expect(preferences.pomodoroPlans == [PomodoroPlan(
            id: id, name: "Read", iconName: "book", colorHex: "34C759",
            focusMinutes: 45, shortBreakMinutes: 10, longBreakMinutes: 30, rounds: 6
        )])
    }

    @Test(arguments: [
        (Schema(versionedSchema: TimeTrackerSchemaV1.self), "169068d1e8bcbdd9"),
        (Schema(versionedSchema: TimeTrackerSchemaV2.self), "1d5cd0ed37c1b753"),
    ])
    func publishedSchemaKeepsItsShape(schema: Schema, expected: String) {
        let columns = schema.entities.flatMap { entity in
            entity.properties.map { "\(entity.name).\($0.name): \($0.valueType)" }
        }
        let digest = SHA256.hash(data: Data(columns.sorted().joined(separator: "\n").utf8))
        #expect(digest.prefix(8).map { String(format: "%02x", $0) }.joined() == expected)
    }

    @Test
    @MainActor
    func v1StoreOpensInV2AndKeepsData() throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "TimeTrackerV1MigrationTest-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "legacy-v1.store")

        let taskID: UUID
        let categoryID: UUID
        let sessionID: UUID
        do {
            let v1Schema = Schema(versionedSchema: TimeTrackerSchemaV1.self)
            let v1Container = try ModelContainer(
                for: v1Schema,
                configurations: [ModelConfiguration("V1", schema: v1Schema, url: storeURL, cloudKitDatabase: .none)]
            )
            let v1Context = ModelContext(v1Container)
            let category = TaskCategory(title: "Reading", deviceID: "v1-device")
            let task = TimeTrackerSchemaV1.TaskNode(title: "DDIA", parentID: nil, deviceID: "v1-device")
            task.notes = "Chapter 6"
            let session = TimeSession(
                taskID: task.id,
                source: .timer,
                deviceID: "v1-device",
                startedAt: Date(timeIntervalSinceReferenceDate: 500_000)
            )
            session.endedAt = Date(timeIntervalSinceReferenceDate: 501_800)
            session.note = "Stopped at p.214"
            v1Context.insert(category)
            v1Context.insert(task)
            v1Context.insert(session)
            v1Context.insert(TimeTrackerSchemaV1.InboxItem(title: "Buy milk", deviceID: "v1-device"))
            let rule = TimeTrackerSchemaV1.TaskRecurrenceRule(
                templateTaskID: task.id, startDayKey: "2026-12-01", timeZoneIdentifier: "Asia/Shanghai", deviceID: "v1-device"
            )
            v1Context.insert(rule)
            v1Context.insert(TimeTrackerSchemaV1.TaskRecurrenceOccurrence(
                ruleID: rule.id, templateTaskID: task.id, occurrenceDayKey: "2026-12-02",
                timeZoneIdentifier: "Asia/Shanghai", deviceID: "v1-device"
            ))
            try v1Context.save()
            taskID = task.id
            categoryID = category.id
            sessionID = session.id
        }

        let v2Schema = TimeTrackerModelRegistry.currentSchema
        let v2Container = try ModelContainer(
            for: v2Schema,
            migrationPlan: TimeTrackerMigrationPlan.self,
            configurations: [ModelConfiguration("V2", schema: v2Schema, url: storeURL, cloudKitDatabase: .none)]
        )
        let v2Context = ModelContext(v2Container)

        let tasks = try v2Context.fetch(FetchDescriptor<TaskNode>())
        let migratedTask = try #require(tasks.first { $0.id == taskID })
        #expect(migratedTask.title == "DDIA")
        #expect(migratedTask.notes == "Chapter 6")
        #expect(migratedTask.completedAt == nil)

        let categories = try v2Context.fetch(FetchDescriptor<TaskCategory>())
        #expect(categories.first { $0.id == categoryID }?.title == "Reading")

        let sessions = try v2Context.fetch(FetchDescriptor<TimeSession>())
        #expect(sessions.first { $0.id == sessionID }?.note == "Stopped at p.214")

        let item = try #require(try v2Context.fetch(FetchDescriptor<InboxItem>()).first)
        #expect(item.title == "Buy milk" && item.trackedTaskID == nil)
        let rule = try #require(try v2Context.fetch(FetchDescriptor<TaskRecurrenceRule>()).first)
        #expect(rule.templateTaskID == taskID && rule.isEnabled && rule.interval == 1 && rule.weekdayMask == 0)
        let occurrence = try #require(try v2Context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).first)
        #expect(occurrence.ruleID == rule.id && occurrence.occurrenceDayKey == "2026-12-02" && occurrence.skippedAt == nil)

        // Verify V2 writes work on the migrated store.
        let line = PageLine(
            dayKey: "2026-12-29",
            kind: .task,
            text: "Continue from p.214",
            taskID: migratedTask.id,
            minutes: 40,
            reason: "Stopped here last night",
            sortOrder: 10,
            deviceID: "v2-device"
        )
        migratedTask.completedAt = Date(timeIntervalSinceReferenceDate: 502_000)
        v2Context.insert(line)
        try v2Context.save()

        let reloadedContext = ModelContext(v2Container)
        let savedLines = try reloadedContext.fetch(FetchDescriptor<PageLine>())
        #expect(savedLines.count == 1)
        #expect(savedLines.first?.taskID == migratedTask.id)
        #expect(savedLines.first?.minutes == 40)
        #expect(try reloadedContext.fetch(FetchDescriptor<TaskNode>()).first { $0.id == taskID }?.completedAt != nil)
    }
}
