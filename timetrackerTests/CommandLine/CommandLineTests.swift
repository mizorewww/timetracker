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
        service = CommandLineService(session: StoreMutationSession(container: context.container))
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
        let state = try await service.state()
        let paper = try #require(state.tasks.first { $0.title == "Paper" })
        let draft = try #require(state.tasks.first { $0.title == "Draft" })
        #expect(paper.categoryID == state.categories.first?.id)
        #expect(paper.dueAt.map { Calendar.current.component(.day, from: $0) } == 31)
        #expect(draft.parentID == paper.id && draft.estimatedMinutes == 45)
        #expect(draft.checklist.map(\.title) == ["Outline", "Write"])
        #expect(state.timers.map(\.taskID) == [draft.id])
    }

    @Test
    func aScriptThatChangesNothingCommitsNothing() async throws {
        try await run("const t = addTask({ title: 'Task', dueAt: '2026-12-31T18:00', notes: 'n' }); t.checklist.push('Item')")
        let state = try await CommandLineCoding.encode(service.state())
        #expect(try CommandLineScript(state: state).run(script: "tasks.map(t => t.title)").commit.isEmpty)
    }

    @Test(arguments: [
        "task('Task').due = '2026-01-01'",
        "tasks.push({ title: 'New' })",
        "task('Task').checklist.pop()",
        "task('Task').checklist.reverse()",
        "task('Task').dueAt = 'soon'",
        "task('missing').archived = true",
        "task('Task').title = 'Changed'; throw new Error('stop')",
        "stop('Task')",
        "addTask({ title: 'New', dueDate: '2026-01-01' })",
    ])
    func aMistakeInAScriptIsReported(script: String) async throws {
        try await run("addTask({ title: 'Task', checklist: ['One', 'Two'] })")
        await #expect(throws: CommandLineError.self) { try await run(script) }
        #expect(try await service.state().tasks.map(\.title) == ["Task"])
    }

    @Test
    func aRefusedChangeSavesNoneOfThem() async throws {
        try await run("const a = addTask({ title: 'A' }); addTask({ title: 'B', parentID: a.id })")
        let error = await #expect(throws: CommandLineError.self) {
            try await run("task('B').title = 'Changed'; task('A').parentID = task('A').children[0].id")
        }
        #expect(error?.code == .refused)
        #expect(try await service.state().tasks.map(\.title) == ["A", "B"])
    }

    @Test
    func aCommitOnAnOlderStateIsAConflict() async throws {
        let stale = try await CommandLineCoding.encode(service.state())
        try await run("addTask({ title: 'Meanwhile' })")
        let error = await #expect(throws: CommandLineError.self) {
            try await run("addTask({ title: 'Late' })", state: stale)
        }
        #expect(error?.code == .conflict)
        #expect(try await service.state().tasks.map(\.title) == ["Meanwhile"])
    }

    @Test
    func aDryRunChecksButSavesNothing() async throws {
        try await run("addTask({ title: 'Task' })", isDryRun: true)
        #expect(try await service.state().tasks.isEmpty)
        await #expect(throws: CommandLineError.self) {
            try await run("addTask({ title: 'Task', estimatedMinutes: 99999 })", isDryRun: true)
        }
    }

    @Test
    func archivingStopsForARunningTimerAndCanBeUndone() async throws {
        try await run("const a = addTask({ title: 'A' }); start(addTask({ title: 'B', parentID: a.id }))")
        await #expect(throws: CommandLineError.self) { try await run("task('A').archived = true") }
        try await run("stopAll(); task('A').archived = true")
        #expect(try await service.state().timers.isEmpty)
        #expect(try await service.state().tasks.first { $0.title == "A" }?.archived == true)

        try await run("task('A').archived = false; task('B').title = 'C'")
        #expect(try await service.state().tasks.contains { $0.title == "C" })
        #expect(try await service.state().tasks.allSatisfy { $0.archived == false })
    }

    @Test
    func aGoalWithRecordedProgressIsKept() async throws {
        try await run("addTask({ title: 'Read', goal: { targetAmount: 10, unitLabel: 'pages' } })")
        let taskID = try #require(try await service.state().tasks.first?.id)
        let entry = TaskQuantityEntry(id: UUID(), taskID: taskID, amount: 3, deviceID: "test")
        context.insert(entry)
        try context.save()

        await #expect(throws: CommandLineError.self) { try await run("task('Read').goal = null") }
        try await run("task('Read').goal.targetAmount = 12")
        #expect(try await service.state().tasks.first?.goal?.targetAmount == 12)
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

        let state = try await service.state()
        #expect(state.tasks.first { $0.title == "Paper" }?.estimatedMinutes == 90)
        #expect(state.tasks.first { $0.title == "Final" }?.dueAt == nil)
        #expect(state.tasks.first { $0.title == "Final" }?.checklist.map(\.done) == [true])
        #expect(state.timers.isEmpty && state.inbox.map(\.title) == ["Milk"])
    }

    // MARK: - One call of the tool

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
        let current: Data = if let state { state } else { try await CommandLineCoding.encode(service.state()) }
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
