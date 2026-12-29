import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Scripts run on a store in memory, through the messages the socket carries.
@Suite(.serialized)
@MainActor
struct CommandLineTests {
    private let context: ModelContext
    private let service: CommandLineService

    init() throws {
        context = try makeTestContext()
        let undoURL = FileManager.default.temporaryDirectory
            .appending(path: "tt-undo-test-\(UUID().uuidString).json")
        service = CommandLineService(
            session: StoreMutationSession(container: context.container),
            undoFileURL: undoURL
        )
    }

    @Test
    func aScriptChangesAndAddsTasksInOneGo() async throws {
        try await run("addTask({ title: 'Paper' })")
        let result = try await run("""
        const paper = task("paper")
        paper.categoryID = addCategory({ title: "Work" }).id
        paper.dueAt = "2026-12-31"
        const draft = addTask({ title: "Draft", parentID: paper.id, estimatedMinutes: 45 })
        draft.checklist.push({ title: "Outline" }, "Write")
        start(draft)
        return paper.children.map(t => [t.path, t.category])
        """)

        #expect(result == #"[["Paper / Draft","Work"]]"#)
        let state = try service.state()
        let tasks = state.db["tasks"] ?? []
        let paper = try #require(tasks.first { $0["title"]?.stringValue == "Paper" })
        let draft = try #require(tasks.first { $0["title"]?.stringValue == "Draft" })
        let categoryID = state.db["taskCategories"]?.first?["id"]?.stringValue
        let assignment = state.db["taskCategoryAssignments"]?.first { $0["taskID"] == paper["id"] }
        #expect(assignment?["categoryID"]?.stringValue == categoryID)
        let dueAt = try #require(paper["dueAt"]?.stringValue.flatMap(CommandLineDate.parse))
        #expect(Calendar.current.component(.day, from: dueAt) == 31)
        #expect(draft["parentID"] == paper["id"] && draft["estimatedSeconds"]?.intValue == 45 * 60)
        let checklistTitles = (state.db["checklistItems"] ?? [])
            .filter { $0["taskID"] == draft["id"] }
            .compactMap { $0["title"]?.stringValue }
        #expect(checklistTitles == ["Outline", "Write"])
        let activeTimers = (state.db["segments"] ?? []).filter { $0["endedAt"] == .null }
        #expect(activeTimers.compactMap { $0["taskID"] } == [draft["id"]!])
    }

    @Test
    func aScriptThatChangesNothingCommitsNothing() async throws {
        try await run("const t = addTask({ title: 'Task', dueAt: '2026-12-31T18:00', notes: 'n' }); t.checklist.push('Item')")
        let state = try CommandLineCoding.encode(service.state())
        #expect(try CommandLineScript(state: state).run(script: "tasks.map(t => t.title)").commit.isEmpty)
    }

    @Test(arguments: [
        "task('Task').due = '2026-01-01'",
        "tasks.push({ title: 'New' })",
        "task('Task').dueAt = 'soon'",
        "task('missing').archived = true",
        "task('Task').title = 'Changed'; throw new Error('stop')",
        "stop('Task')",
        "addTask({ title: 'New', dueDate: '2026-01-01' })",
    ])
    func aMistakeInAScriptIsReported(script: String) async throws {
        try await run("addTask({ title: 'Task', checklist: ['One', 'Two'] })")
        await #expect(throws: CommandLineError.self) { try await run(script) }
        #expect(try taskTitles() == ["Task"])
    }

    @Test
    func aRefusedChangeSavesNoneOfThem() async throws {
        try await run("const a = addTask({ title: 'A' }); addTask({ title: 'B', parentID: a.id })")
        let error = await #expect(throws: CommandLineError.self) {
            try await run("task('B').title = 'Changed'; task('A').parentID = task('A').children[0].id")
        }
        #expect(error?.code == .refused)
        #expect(try taskTitles() == ["A", "B"])
    }

    @Test
    func aCommitOnAnOlderStateIsAConflict() async throws {
        try await run("addTask({ title: 'Original' })")
        let stale = try CommandLineCoding.encode(service.state())
        try await run("task('Original').title = 'Meanwhile'")
        let error = await #expect(throws: CommandLineError.self) {
            try await run("task('Original').title = 'Late'", state: stale)
        }
        #expect(error?.code == .conflict)
        #expect(try taskTitles() == ["Meanwhile"])
    }

    @Test
    func aDryRunChecksButSavesNothing() async throws {
        try await run("addTask({ title: 'Task' })", isDryRun: true)
        #expect(try taskTitles().isEmpty)
        await #expect(throws: CommandLineError.self) {
            try await run("addTask({ title: 'Task', estimatedMinutes: 99999 })", isDryRun: true)
        }
    }

    @Test
    func archivingStopsForARunningTimerAndCanBeUndone() async throws {
        try await run("const a = addTask({ title: 'A' }); start(addTask({ title: 'B', parentID: a.id }))")
        await #expect(throws: CommandLineError.self) { try await run("task('A').archived = true") }
        try await run("stopAll(); task('A').archived = true")
        let afterArchive = try service.state()
        let activeAfterStop = (afterArchive.db["segments"] ?? []).filter { $0["endedAt"] == .null }
        #expect(activeAfterStop.isEmpty)
        #expect(afterArchive.db["tasks"]?.first { $0["title"]?.stringValue == "A" }?["archivedAt"] != .null)

        try await run("task('A').archived = false; task('B').title = 'C'")
        let restored = try service.state()
        #expect(restored.db["tasks"]?.contains { $0["title"]?.stringValue == "C" } == true)
        #expect((restored.db["tasks"] ?? []).allSatisfy { $0["archivedAt"] == .null })
    }

    @Test
    func quantityGoalFollowsAppUnitLockAndCascadeDeleteRules() async throws {
        try await run("addTask({ title: 'Read', goal: { targetAmount: 10, unitLabel: 'pages' } })")
        let taskID = try #require(try service.state().db["tasks"]?.first?["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
        let entry = TaskQuantityEntry(id: UUID(), taskID: taskID, amount: 3, deviceID: "test")
        context.insert(entry)
        try context.save()

        await #expect(throws: CommandLineError.self) { try await run("task('Read').goal.unitLabel = 'chapters'") }
        try await run("task('Read').goal.targetAmount = 12")
        #expect(try service.state().db["taskQuantityGoals"]?.first?["targetAmount"]?.intValue == 12)
        try await run("task('Read').goal = null")
        let state = try service.state()
        #expect((state.db["taskQuantityGoals"] ?? []).isEmpty)
        #expect((state.db["taskQuantityEntries"] ?? []).isEmpty)
    }

    @Test
    func commandsForPeopleTakeTheSamePath() async throws {
        try await command("add", "Paper", "--estimate", "1h30m")
        try await command("add", "Draft", "--parent", "Paper", "--due", "2026-12-31")
        try await command("set", "Draft", "--due", "none", "--title", "Final")
        try await command("check", "Final", "--add", "Outline")
        try await command("check", "Final", "1")
        try await command("start", "Final")
        #expect(try await command("list").contains("Paper / Final"))
        try await command("stop")
        try await command("inbox", "Milk")

        let state = try service.state()
        let tasks = state.db["tasks"] ?? []
        let paper = tasks.first { $0["title"]?.stringValue == "Paper" }
        let finalTask = tasks.first { $0["title"]?.stringValue == "Final" }
        #expect(paper?["estimatedSeconds"]?.intValue == 90 * 60)
        #expect(finalTask?["dueAt"] == .null)
        let items = (state.db["checklistItems"] ?? []).filter { $0["taskID"] == finalTask?["id"] }
        #expect(items.compactMap { $0["isCompleted"]?.boolValue } == [true])
        let activeTimers = (state.db["segments"] ?? []).filter { $0["endedAt"] == .null }
        let inboxTitles = (state.db["inboxItems"] ?? []).compactMap { $0["title"]?.stringValue }
        #expect(activeTimers.isEmpty && inboxTitles == ["Milk"])
    }

    // MARK: - One call of the tool

    private func taskTitles() throws -> [String] {
        try (service.state().db["tasks"] ?? []).compactMap { $0["title"]?.stringValue }
    }

    @discardableResult
    private func run(_ script: String, state: Data? = nil, isDryRun: Bool = false) async throws -> String {
        try await commit(state: state, isDryRun: isDryRun) { try $0.run(script: script) }
    }

    @discardableResult
    private func command(_ name: String, _ arguments: String...) async throws -> String {
        try await commit { try $0.run(command: name, arguments: arguments) }
    }

    private func commit(
        state: Data? = nil,
        isDryRun: Bool = false,
        _ run: (CommandLineScript) throws -> CommandLineScript.Output
    ) async throws -> String {
        let current: Data = if let state { state } else { try CommandLineCoding.encode(service.state()) }
        let output = try run(CommandLineScript(state: current))
        guard output.commit.isEmpty == false else { return output.result }
        var commit = output.commit
        commit.isDryRun = isDryRun
        let request = try CommandLineCoding.encode(CommandLineRequest(commit: commit))
        let reply = try await CommandLineCoding.decode(CommandLineReply.self, from: service.reply(to: request))
        if let error = reply.error { throw error }
        return output.result
    }
}
