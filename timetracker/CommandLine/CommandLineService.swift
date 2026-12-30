import Foundation
import SwiftData

/// Answers the command line in the app: projects every business table off the
/// main thread, has a `CommandLineTransaction` write what a script changed in one
/// atomic save, and keeps what undo needs of the last write.
nonisolated struct CommandLineService: Sendable {
    let session: StoreMutationSession
    var undoFileURL: URL?

    init(session: StoreMutationSession, undoFileURL: URL? = nil) {
        self.session = session
        self.undoFileURL = undoFileURL ?? Self.defaultUndoFileURL
    }

    /// Runs off the main actor so large reads and JSON encoding never block UI.
    @concurrent
    func reply(to data: Data) async -> Data {
        do {
            let request = try CommandLineCoding.decode(CommandLineRequest.self, from: data)
            if request.undo == true {
                return try await CommandLineCoding.encode(CommandLineReply(changes: undo(isDryRun: request.isDryRun == true)))
            } else if let commit = request.commit {
                return try await CommandLineCoding.encode(CommandLineReply(changes: save(commit)))
            } else {
                return try CommandLineCoding.encode(CommandLineReply(state: state(request.read)))
            }
        } catch {
            return (try? CommandLineCoding.encode(CommandLineReply(error: CommandLineError(refusal: error)))) ?? Data()
        }
    }

    func state(_ read: CommandLineRead? = nil) throws -> CommandLineState {
        try session.withLockedFreshContext { context in
            let all = DatabaseSchema.tables, readsTrash = read?.trash ?? true, reader = DatabaseReader(context)
            if let unknown = read?.tables?.first(where: { name in !all.contains { $0.name == name } }) {
                throw CommandLineError(code: .usage, message: "Unknown table \"\(unknown)\". Tables: \(all.map(\.name).joined(separator: ", ")), trash")
            }
            var db = try records(read, reader: reader), trash: [String: [[String: JSONValue]]] = [:]
            for table in all where read?.tables?.contains(table.name) ?? true {
                guard readsTrash || db[table.name] == nil else { continue }
                let p = try table.project(reader: reader)
                db[table.name] = db[table.name] ?? p.active
                if readsTrash { trash[table.name] = p.trashed }
            }
            let tasks = SwiftDataTaskRepository(context: context), nodes = try tasks.allNodes()
            let facts = try tasks.recurrenceFacts(tasks: nodes), taskByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            let work = TaskTrackingAvailabilityService.directWorkTaskIDs(tasks: nodes, recurrenceRules: facts.rules, recurrenceOccurrences: facts.occurrences)
            let lines = try db["pageLines"] == nil ? [] : DatabaseSchema.pageLinesTable.fetchWinners(reader: reader)
            return CommandLineState(
                schema: all.map(\.schemaDescriptor), db: db.filter { read?.tables?.contains($0.key) ?? true }, trash: readsTrash ? trash : nil, read: read,
                workTaskIDs: facts.rules.reduce(into: [:]) { $0[$1.templateTaskID.uuidString] = facts.actionTaskID(for: $1.templateTaskID) },
                schedules: facts.rules.filter(\.isEnabled).reduce(into: [:]) { $0[$1.templateTaskID.uuidString] = TaskRecurrenceSchedule(rule: $1)?.summaryText() },
                openTaskIDs: work.filter { facts.workTaskID(for: $0) == $0 },
                doneLineIDs: lines.filter { $0.deletedAt == nil && $0.isCompleted(taskByID: taskByID, recurrence: facts) }.map(\.id),
                timeZoneIdentifier: TimeZone.autoupdatingCurrent.identifier,
                unassignedTask: .init(id: TimeSession.unassignedTaskID, title: AppStrings.localized("task.unassigned"), names: Bundle.main.localizations.compactMap {
                    Bundle.main.path(forResource: $0, ofType: "lproj").flatMap(Bundle.init(path:))?.localizedString(forKey: "task.unassigned", value: nil, table: nil)
                })
            )
        }
    }

    /// The time records of the days asked for and the running ones, with their
    /// sessions and Pomodoro runs; nothing when all are wanted.
    private func records(_ read: CommandLineRead?, reader: DatabaseReader) throws -> [String: [[String: JSONValue]]] {
        guard let read, read.from != nil || read.to != nil else { return [:] }
        let time = SwiftDataTimeTrackingRepository(context: reader.context)
        let segments = try (time.segments(
            from: read.from.flatMap(CommandLineDate.parse) ?? .distantPast, to: read.to.flatMap(CommandLineDate.parse) ?? .distantFuture
        ) + time.activeSegments()).deduplicatedByID()
        let sessionIDs = Set(segments.map(\.sessionID)), runs = DatabaseSchema.pomodoroRunsTable
        let finishedRuns = try Set(SwiftDataPomodoroRepository(context: reader.context, timeRepository: time).finishedRuns(of: segments).map(\.run.id))
        return try [
            "segments": DatabaseSchema.segmentsTable.project(segments),
            "sessions": DatabaseSchema.sessionsTable.project(time.sessions(ids: sessionIDs)),
            "pomodoroRuns": runs.project(runs.fetchWinners(reader: reader).filter { $0.deletedAt == nil && ($0.sessionID.map(sessionIDs.contains) == true || finishedRuns.contains($0.id)) }),
        ]
    }

    @MainActor
    @discardableResult
    func save(_ commit: CommandLineCommit) throws -> [String] {
        guard !commit.isEmpty else { return [] }
        let outcome = try perform(isDryRun: commit.isDryRun == true) { try $0.write(commit) }
        guard commit.isDryRun != true, !outcome.changes.isEmpty, let url = undoFileURL else { return outcome.lines }
        do { try CommandLineCoding.encode(outcome.changes).write(to: url, options: .atomic) }
        catch {
            try? FileManager.default.removeItem(at: url)
            return outcome.lines + ["! undo not saved: \(error.localizedDescription)"]
        }
        return outcome.lines
    }

    @MainActor
    func undo(isDryRun: Bool = false) throws -> [String] {
        guard let url = undoFileURL, let data = try? Data(contentsOf: url), !data.isEmpty else { throw CommandLineError(code: .refused, message: "Nothing to undo.") }
        let log = try CommandLineCoding.decode([CommandLineCommit.RowChange].self, from: data)
        let outcome = try perform(isDryRun: isDryRun) { try $0.undo(log) }
        if !isDryRun { try? FileManager.default.removeItem(at: url) }
        return outcome.lines
    }

    @MainActor
    private func perform(
        isDryRun: Bool, _ body: (CommandLineTransaction) throws -> CommandLineTransaction.Outcome
    ) throws -> CommandLineTransaction.Outcome {
        if isDryRun {
            return try session.withLockedFreshContext { context in
                defer { context.rollback() }
                return try body(CommandLineTransaction(context: context))
            }
        }
        let outcome = try session.withFreshMutationContext { try body(CommandLineTransaction(context: $0)) }
        SystemActionEffects.apply(events: outcome.events)
        return outcome
    }

    private static var defaultUndoFileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.me.mezorewww.timetracker")?
            .appending(path: AppRuntimeEnvironment.isTestHost ? "cli-undo-test.json" : "cli-undo.json")
    }
}

private nonisolated extension CommandLineError {
    init(refusal error: any Error) {
        self = switch error {
        case let error as CommandLineError: error
        case is DecodingError, is EncodingError: CommandLineError(code: .refused, message: String(describing: error))
        default: CommandLineError(code: .refused, message: error.localizedDescription)
        }
    }
}
