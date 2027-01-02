import Foundation
import SwiftData

/// One write of `tt` inside its store transaction, always in this order,
/// whatever the order in the script:
///
/// 1. rows without a date of their own, and which tasks are above which;
/// 2. what repeats, which ends or generates today's task;
/// 3. what acts on the task of a day, now that it is known: ticks, skips,
///    time and amounts;
/// 4. archiving and deleting;
/// 5. starting timers.
///
/// Rules are those of the app's commands. `undo` is another way: it only asks
/// whether something changed since, and puts the rows back as they were.
@MainActor
final class CommandLineTransaction {
    typealias RowChange = CommandLineCommit.RowChange
    typealias Row = [String: JSONValue]

    struct Outcome {
        /// What undo takes back.
        var changes: [RowChange] = []
        var lines: [String] = []
        var events: Set<StoreDomainEvent> = []
    }

    /// A row that the script added, changed or brought back from the trash.
    private struct Edit {
        let id: UUID
        let before: Row?
        let fields: Row
        let isNew: Bool

        /// Whether the script gives `field` a value. One back from the trash
        /// only is what it was.
        func sets(_ field: String) -> Bool {
            before == nil ? isNew && fields[field] ?? .null != .null : fields[field] != nil
        }
    }

    private let context: ModelContext
    private let reader: DatabaseReader
    private let ledger: LedgerTransaction
    private let recurrence: TaskRecurrenceService
    private let deviceID = DeviceIdentity.current
    private var now: Date { ledger.now }

    private let rows: CommandLineRows
    private var edits: [String: [Edit]] = [:]
    private var deleted: [String: Set<UUID>] = [:]
    /// Today's tasks that went on as the task that stopped repeating.
    private var mergedTaskIDs: [UUID: UUID] = [:]

    init(context: ModelContext) {
        let now = Date()
        self.context = context
        reader = DatabaseReader(context)
        ledger = LedgerTransaction(context: context, now: now)
        recurrence = TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: now)
        rows = CommandLineRows(reader: reader)
    }

    func write(_ commit: CommandLineCommit) throws -> Outcome {
        try commit.changes.forEach(rows.checkColumns)
        try checkTicks(commit)
        // A day that has begun does not belong to the script, so undo leaves it.
        var events = try recurrence.generateToday()
        let begun = reader.changedIDs
        let time: Set = ["sessions", "segments", "pomodoroRuns"], touched = Set(commit.changes.map(\.table))
        let movesTime = !commit.stops.isEmpty || !commit.starts.isEmpty || !touched.isDisjoint(with: time.union(["taskRecurrenceRules"]))
        try rows.capture { movesTime || !time.contains($0) }
        try checkConflicts(commit)
        let versions = try commit.known == nil ? [:] : rows.tables.reduce(into: [:]) { $0[$1.name] = try $1.versions(reader: reader) }
        for (table, changes) in Dictionary(grouping: commit.changes, by: \.table) {
            let stored = try rows.table(table).storedIDs(reader: reader)
            edits[table] = changes.compactMap { ch in
                ch.after.map { Edit(id: ch.id, before: ch.before, fields: $0, isNew: ch.before == nil && !stored.contains(ch.id)) }
            }
            deleted[table] = Set(changes.filter { $0.after == nil }.map(\.id))
        }
        let days = try changesDays ? recurrence.currentDays() : [:]
        let running = try edits["inboxItems"] == nil ? nil : StoreScopedInboxCommandCoordinator.trackedTaskID(at: now, context: context)
        for stop in commit.stops { _ = try StoreScopedTimerCommandCoordinator.stop(segmentID: stop.segmentID, note: stop.note, in: ledger) }

        for table in rows.tables where !time.union(["taskRecurrenceRules", "taskQuantityGoals", "taskQuantityEntries"]).contains(table.name) { try put(table.name) }
        try put("taskQuantityGoals", only: Set((edits["taskQuantityGoals"] ?? []).filter { $0.before == nil }.map(\.id)))
        try placeTasks()
        try colorTasks()
        try fillInbox(running: running)
        try planLines()

        try events.formUnion(saveRules())
        if changesDays { try events.formUnion(recurrence.generateToday(after: days)) }
        let named = deleted
        try changeGoals()

        // A day that was skipped cannot be done, nor the other way around.
        try skipDays(false)
        try refusePlansOnSkippedDays()
        try complete(commit.completions)
        try skipDays(true)
        try recordTime()
        for item in commit.notes { if let record = try ledger.time.segments(ids: [item.segmentID]).first { _ = try ledger.setNote(item.note, of: record) } }
        try recordAmounts()

        try archive()
        let present = try commit.known == nil ? [:] : rows.tables.reduce(into: [:]) { $0[$1.name] = try $1.liveIDs(reader: reader) }
        try delete()
        if let known = commit.known { try rows.checkCascade(named, present: present, known: known, versions: versions) }

        try CommandLineValidation.validate(
            fields: edits.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, Set($0.fields.keys)) }) }, before: rows.before, reader: reader
        )
        try checkResult(commit.changes.map { ch in
            try RowChange(table: ch.table, id: ch.id, before: ch.before, after: ch.after.map { try CommandLineValidation.normalized($0, in: rows.table(ch.table), id: ch.id) })
        })
        for item in commit.notes + commit.stops.filter({ $0.note != nil }).map({ .init(segmentID: $0.segmentID, note: $0.note) }) {
            guard let record = try ledger.time.segments(ids: [item.segmentID]).first, let session = try ledger.time.session(id: record.sessionID) else { continue }
            if session.note != UserText.note(item.note) { throw refusal("segments", record.id, "its session cannot have two notes. Give one.") }
        }

        for start in commit.starts {
            try refusing(name: "start \"\(RowNames(reader).task(start.taskID) ?? start.taskID.uuidString)\"") {
                _ = try StoreScopedTimerCommandCoordinator.start(
                    taskID: current(start.taskID), source: .shortcut, alongside: start.alongside, in: ledger
                )
            }
        }
        return try finish(events: events, begun: begun, named: Set(edits.values.joined().map(\.id)))
    }

    private var changesDays: Bool { edits["taskRecurrenceRules"] != nil || edits["tasks"] != nil }

    /// Puts back what `log` changed, unless a row of it is no longer as `log`
    /// left it, or a row was added to one that would go.
    func undo(_ log: [RowChange]) throws -> Outcome {
        let changes = log.map { RowChange(table: $0.table, id: $0.id, before: $0.after, after: $0.before) }
        // Only a row that goes can matter to other tables.
        let touched = Set(changes.map(\.table)), time: Set = ["sessions", "segments"], isRemoving = changes.contains { $0.after == nil }
        try rows.capture { isRemoving || touched.contains($0) || time.contains($0) && !touched.isDisjoint(with: time) }
        for ch in changes { try rows.checkConflict(ch, since: "that write") }
        let grouped = Dictionary(grouping: changes, by: \.table)
        let logged = grouped.mapValues { Set($0.map(\.id)) }
        deleted = grouped.mapValues { Set($0.filter { $0.after == nil }.map(\.id)) }
        deleted.merge(rows.laterDays(of: deleted, besides: logged)) { $0.union($1) }
        try rows.checkAddedLater(to: deleted, besides: logged)
        for (name, ids) in deleted { try rows.table(name).applyDeletes(ids: ids, at: now, deviceID: deviceID, reader: reader) }
        for (name, back) in Dictionary(grouping: log.filter { $0.trashed != nil }, by: \.table) {
            try rows.table(name).applyTrash(back.reduce(into: [:]) { $0[$1.id] = $1.trashed }, at: now, deviceID: deviceID, reader: reader)
        }
        for (name, changes) in grouped {
            let table = try rows.table(name), back = changes.compactMap { ch in ch.after.map { (id: ch.id, after: $0, isCreateOrRestore: ch.before == nil) } }
            try table.applyUpserts(back, protectedIDs: Set((rows.before[name] ?? [:]).keys), at: now, deviceID: deviceID, reader: reader)
            try table.checkUnique(touchedIDs: Set(back.map(\.id)), reader: reader)
        }
        _ = try updateBounds(records: Set(grouped["segments"]?.map(\.id) ?? []), sessions: Set(grouped["sessions"]?.map(\.id) ?? []))
        try checkTasks(of: grouped)
        try checkResult(changes)
        return try finish(named: nil)
    }

    private func finish(events: Set<StoreDomainEvent> = [], begun: Set<UUID> = [], named: Set<UUID>?) throws -> Outcome {
        for (taskID, timers) in try Dictionary(grouping: ledger.time.activeSegments(), by: \.taskID)
            where timers.count > 1 && timers.contains(where: { reader.changedIDs.contains($0.id) })
        {
            throw try CommandLineError(code: .refused, message: "segments \"\(RowNames(reader).task(taskID) ?? taskID.uuidString)\": task already has a running timer.")
        }
        // What one write deletes has one `deletedAt`, by which restore finds it.
        let gone = context.changedModelsArray.compactMap { $0 as? any SoftDeletablePersistentUUIDModel }.filter { $0.deletedAt.map { $0 >= now } == true }
        if let latest = gone.compactMap(\.deletedAt).max() {
            for row in gone { (row.updatedAt, row.deletedAt) = (latest, latest) }
        }
        let changes = try rows.changes()
        return try Outcome(
            changes: changes, lines: rows.lines(changes, named: named, begun: begun), events: rows.events(of: changes).union(ledger.events).union(events)
        )
    }

    // MARK: - Checks

    private func checkConflicts(_ commit: CommandLineCommit) throws {
        for stop in commit.stops where rows.before["segments"]?[stop.segmentID]?["endedAt"] != .null {
            throw CommandLineError(code: .conflict, message: "segments (\(stop.segmentID.uuidString)).endedAt: timer is no longer running.")
        }
        for ch in commit.changes { try rows.checkConflict(ch) }
        try rows.checkKeys(commit.changes)
    }

    /// Undo does not run a timer for a task that was deleted since, or put a
    /// subtask below one.
    private func checkTasks(of changes: [String: [RowChange]]) throws {
        let live = try DatabaseSchema.tasksTable.liveIDs(reader: reader)
        for (name, field) in [("segments", "taskID"), ("pomodoroRuns", "taskID"), ("tasks", "parentID")] where changes[name] != nil {
            for row in try rows.table(name).activeWritableRows(ids: Set((changes[name] ?? []).map(\.id)), reader: reader).values {
                guard name == "tasks" || row["endedAt"] == .null, let taskID = row[field]?.uuid, taskID != TimeSession.unassignedTaskID, !live.contains(taskID) else { continue }
                throw try CommandLineError(code: .conflict, message: "Cannot undo: \"\(RowNames(reader).task(taskID) ?? taskID.uuidString)\" was deleted since.")
            }
        }
    }

    /// Whether tasks and lines are still as done as they were read. That was
    /// before today's tasks were generated, so it is asked before that too.
    private func checkTicks(_ commit: CommandLineCommit) throws {
        guard !commit.completions.isEmpty else { return }
        let isDone = try completionLookup(), added = Set(commit.changes.filter { $0.before == nil }.map(\.id))
        for item in commit.completions where !added.contains(item.id) {
            guard let isDone = try isDone(item.table, item.id) else {
                throw CommandLineError(code: .conflict, message: "\(item.table) (\(item.id.uuidString)): row was deleted or does not exist.")
            }
            guard isDone == item.wasCompleted else {
                throw CommandLineError(code: .conflict, message: "\(item.table) (\(item.id.uuidString)).completedAt: changed since read.")
            }
        }
    }

    /// Whether a task or a line shows as done.
    private func completionLookup() throws -> (_ table: String, _ id: UUID) throws -> Bool? {
        let nodes = try ledger.tasks.allNodes(), facts = try ledger.tasks.recurrenceFacts(tasks: nodes), taskByID = nodes.latestByID()
        return { [context] table, id in
            if table == "tasks" { return taskByID[facts.actionTaskID(for: id)]?.isCompleted }
            return try StoreScopedPageLineCommandCoordinator.visibleLine(id: id, context: context)?.isCompleted(taskByID: taskByID, recurrence: facts)
        }
    }

    /// Whatever was asked for is there now, or nothing is saved: a value that no
    /// step took is not dropped in silence. A new row does not ask for `null`,
    /// and one from the trash only for what it did not have there.
    private func checkResult(_ changes: [RowChange]) throws {
        let facts = try ledger.tasks.recurrenceFacts()
        for (name, changes) in Dictionary(grouping: changes, by: \.table) {
            let table = try rows.table(name), dates = table.dateFieldNames
            let stored = try table.activeWritableRows(ids: Set(changes.map(\.id)), reader: reader)
            for ch in changes {
                guard let after = ch.after, let row = stored[ch.id] else {
                    // A rule that ends is switched off when it has had days, and goes when it has not.
                    let isEnding = name == "taskRecurrenceRules" && (ch.after == nil || ch.after?["isEnabled"] == .bool(false))
                    if isEnding || (ch.after == nil && stored[ch.id] == nil) { continue }
                    throw refusal(name, ch.id, ch.after == nil ? "it would still be there." : "it was changed, but would be deleted too. Do one of the two.")
                }
                for (field, value) in try table.normalized(after, id: ch.id).sorted(by: { $0.key < $1.key }) {
                    if ch.before == nil, value == rows.trashed[name]?[ch.id]?[field] ?? .null { continue }
                    if CommandLineRows.isEqual(row[field], value, isDate: dates.contains(field)) { continue }
                    if try isConverted(field, value, in: row, of: ch, facts) { continue }
                    let names = try RowNames(reader), text = { CommandLineRows.text($0, of: field, in: table, names: names) }
                    throw refusal(name, ch.id, "\(field) was set to \(text(value)), but would be \(text(row[field])).")
                }
            }
        }
    }

    /// Where the app keeps something else than it was given, on purpose.
    private func isConverted(_ field: String, _ value: JSONValue, in row: Row, of ch: RowChange, _ facts: TaskRecurrenceFacts) throws -> Bool {
        func isSameTask(_ value: JSONValue?, _ other: JSONValue?) -> Bool {
            guard let id = value?.uuid, let other = other?.uuid else { return false }
            return facts.isSameTask(current(id), other)
        }
        func isTick(of taskID: UUID?) throws -> Bool { try taskID.flatMap(ledger.tasks.task(id:))?.completedAt.toJSON == value }
        return switch (ch.table, field) {
        // A repeating task stands for that of the day, and the last day for the task that stopped repeating.
        case (_, "taskID"), (_, "parentID"), (_, "projectID"), (_, "trackedTaskID"): isSameTask(value, row[field])
        case ("syncedPreferences", "value"): value.arrayValue.map { .array($0.map { $0.uuid.map { current($0).toJSON } ?? $0 }) == row[field] } ?? false
        case ("taskQuantityEntries", "quantityGoalID"):
            [ch.after?["taskID"]?.uuid, row["taskID"]?.uuid.map(facts.repeatingTaskID)].contains { $0.map { TaskProgressIdentity.quantityGoalID(taskID: $0).toJSON } == value }
        // Its records are of several days, so each day has a session.
        case ("segments", "sessionID"): ch.after?["taskID"] != row["taskID"] && isSameTask(ch.after?["taskID"], row["taskID"])
        // The task that is done, not the one that repeats or the line.
        case ("tasks", "completedAt"): try isTick(of: facts.actionTaskID(for: current(ch.id)))
        case ("pageLines", "completedAt"): try isTick(of: StoreScopedPageLineCommandCoordinator.visibleLine(id: ch.id, context: context)?.workTaskID(in: facts))
        // What has a time takes some.
        case ("pageLines", "minutes"): value == .null && row["startsAt"] != .null
        default: false
        }
    }

    private func refusal(_ table: String, _ id: UUID, _ reason: String) -> CommandLineError {
        let name = try? rows.table(table).descriptions(of: [id], names: RowNames(reader), reader: reader)[id]
        return CommandLineError(code: .refused, message: "\(table) (\(id.uuidString))\(name.map { " \"\($0)\"" } ?? ""): \(reason)")
    }

    /// Says which row or task a command of the app refused.
    private func refusing<Result>(_ table: String = "", _ id: UUID = UUID(), name: String? = nil, _ body: () throws -> Result) throws -> Result {
        do { return try body() } catch let error as CommandLineError { throw error } catch {
            let reason = (error as? DatabaseFieldError).map { "\($0.field): \($0.reason)." } ?? error.localizedDescription
            throw name.map { CommandLineError(code: .refused, message: "\($0): \(reason)") } ?? refusal(table, id, reason)
        }
    }

    // MARK: - 1. Rows

    /// What a later step writes. A row back from the trash is as it was.
    private func isLater(_ field: String, _ value: JSONValue, in table: String, of edit: Edit) -> Bool {
        if CommandLineRows.isSessionBound(field, of: table) { return true }
        guard edit.before != nil || edit.isNew else { return false }
        return switch (table, field) {
        case ("tasks", "parentID"), ("tasks", "completedAt"), ("pageLines", "completedAt"): true
        case ("tasks", "archivedAt"): value != .null
        case ("taskRecurrenceOccurrences", "skippedAt"): edit.before != nil
        case ("segments", "taskID"): edit.before != nil && edit.fields["sessionID"] == nil
        default: false
        }
    }

    private func put(_ name: String, only ids: Set<UUID>? = nil) throws {
        let table = try rows.table(name), edits = (edits[name] ?? []).filter { ids?.contains($0.id) ?? true }
        guard !edits.isEmpty else { return }
        let batch = try edits.map { edit in
            var fields = try CommandLineValidation.normalized(edit.fields, in: table, id: edit.id).filter { !isLater($0.key, $0.value, in: name, of: edit) }
            if let taskID = fields["taskID"]?.uuid { fields["taskID"] = current(taskID).toJSON }
            return (id: edit.id, after: fields, isCreateOrRestore: edit.before == nil)
        }
        let kept = Set((rows.before[name] ?? [:]).keys).subtracting(deleted[name] ?? []).union(edits.map(\.id))
        try table.applyUpserts(batch, protectedIDs: kept, at: now, deviceID: deviceID, reader: reader)
    }

    /// A new task without a color gets the one that it would get in the app.
    private func colorTasks() throws {
        let new = (edits["tasks"] ?? []).filter { $0.isNew && !$0.sets("colorHex") }.map(\.id)
        guard !new.isEmpty else { return }
        var plain = Set(new)
        let nodes = try ledger.tasks.allNodes(), taskByID = nodes.latestByID()
        var colored = nodes.filter { !plain.contains($0.id) }
        func color(_ task: TaskNode) {
            guard plain.remove(task.id) != nil else { return }
            if let parent = task.parentID.flatMap({ taskByID[$0] }) { color(parent) }
            task.colorHex = SwiftDataTaskRepository.colorForNewTask(parentID: task.parentID, among: colored)
            colored.append(task)
        }
        for id in new { if let task = taskByID[id] { color(task) } }
    }

    private func current(_ taskID: UUID) -> UUID { mergedTaskIDs[taskID] ?? taskID }

    /// Puts tasks and project lines where the app would let them go. What this
    /// script brings back is there already, and what it archives still is.
    private func placeTasks() throws {
        // What stays where it is may be in a place that takes nothing new.
        func goes(_ edit: Edit, _ field: String) -> Bool { edit.sets(field) && (edit.before == nil || edit.before?[field] != edit.fields[field]) }
        let tasks = edits["tasks"] ?? [], lines = (edits["pageLines"] ?? []).filter { goes($0, "projectID") }
        let moved = tasks.filter { goes($0, "parentID") }, isBack = { (edit: Edit) in edit.fields["archivedAt"] == .null && edit.before?["archivedAt"] ?? .null != .null }
        guard !moved.isEmpty || !lines.isEmpty || tasks.contains(where: isBack) else { return }
        let nodes = try ledger.tasks.allNodes(), taskByID = nodes.latestByID()
        // All leave before the first arrives, so that two can change places.
        for edit in moved where edit.before != nil { taskByID[edit.id]?.parentID = nil }
        let visible = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes)
        var parentIDs = TaskTreeService.parentIDs(of: nodes)
        for edit in moved {
            guard let task = taskByID[edit.id] else { continue }
            try refusing("tasks", edit.id) {
                let parentID = try UUID?.fromJSON(edit.fields["parentID"] ?? .null, field: "parentID")
                // One that is not there is left to the check of references.
                if parentID.map({ taskByID[$0] != nil }) ?? true {
                    try SwiftDataTaskRepository.validateMove(task, to: parentID, visibleTaskIDs: visible, parentIDs: parentIDs)
                }
                (task.parentID, parentIDs[task.id]) = (parentID, parentID)
                task.markMutated(at: now, deviceID: deviceID)
                // Only a task at the top has a category.
                if parentID != nil, edit.before?["parentID"] == .null { try ledger.tasks.setCategoryAssignment(categoryID: nil, forRootTaskID: task.id, now: now) }
            }
        }
        for edit in lines {
            guard let id = edit.fields["projectID"]?.uuid, taskByID[id] != nil, !visible.contains(id) else { continue }
            throw refusal("pageLines", edit.id, TaskLifecycleMutationError.parentUnavailable.localizedDescription)
        }
        for edit in tasks where isBack(edit) {
            try refusing("tasks", edit.id) { try StoreScopedTaskLifecycleCommandCoordinator.validateUnarchive(taskID: edit.id, tasks: nodes) }
        }
    }

    /// A new inbox item remembers the task that was running, also where the
    /// script stops it.
    private func fillInbox(running: UUID?) throws {
        let named = (edits["inboxItems"] ?? []).filter { $0.fields["title"] != nil }
        guard !named.isEmpty else { return }
        let items = try DatabaseSchema.inboxItemsTable.fetchWinners(reader: reader).latestByID()
        for edit in named {
            items[edit.id]?.suggestionRevisionID = UUID()
            if edit.isNew, edit.fields["trackedTaskID"] == nil { items[edit.id]?.trackedTaskID = running }
        }
    }

    /// Plans lines as the app does: on another day a line goes last and keeps its
    /// time of day, and one with a time takes as long as its task.
    private func planLines() throws {
        let edits = (edits["pageLines"] ?? []).filter { $0.before != nil || $0.isNew }
        let lines = try edits.isEmpty ? [:] : DatabaseSchema.pageLinesTable.fetchWinners(reader: reader).latestByID()
        for edit in edits {
            guard let line = lines[edit.id] else { continue }
            func require(_ isRight: Bool, _ reason: String) throws { if !isRight { throw refusal("pageLines", edit.id, reason) } }
            let asked = Set(edit.fields.keys), minutes = 1 ... TaskEstimatePolicy.minuteRange.upperBound
            try require(PageLineKind(rawValue: line.kindRaw) != nil, CommandLineValidation.unknown("kind", line.kindRaw, PageLineKind.self))
            try require(line.minutes.map(minutes.contains) ?? true, "minutes must be in \(minutes).")
            // A line that is given a task is a task line, and only such a line has a time.
            if line.taskID != nil, !asked.contains("kind") { line.kind = .task }
            if line.kind != .task {
                try require(!edit.sets("startsAt") || edit.fields["startsAt"] == .null, "only a task line has a time. Give it a task, or leave out startsAt.")
                line.startsAt = nil
            }
            if line.kind != .task || asked.contains("text") { line.dropWhatNoLongerApplies() }
            guard line.projectID == nil else { continue }
            try require(line.kind != .task || line.taskID != nil || asked.isDisjoint(with: ["kind", "taskID"]), "a task line needs a task.")
            try require(TaskRecurrenceDayKey.isCanonical(line.dayKey), "dayKey must be YYYY-MM-DD.")
            guard !asked.isDisjoint(with: ["dayKey", "startsAt", "minutes"]) else { continue }
            let isCleared = edit.fields["minutes"] == .null && edit.before?["minutes"] ?? .null != .null
            try require(line.startsAt == nil || !isCleared, "a line with a time takes some minutes. Set startsAt to null too.")

            let dayKey = line.dayKey, oldDayKey = edit.before?["dayKey"]?.stringValue
            var startsAt = line.startsAt
            if oldDayKey != nil, edit.fields["startsAt"] == nil, let time = startsAt, let day = TaskRecurrenceDayKey.date(from: dayKey, timeZone: .current) {
                startsAt = TimelineDateMath.movingTimeOfDay(time, toDay: day)
            }
            let day = startsAt.map { TaskRecurrenceDayKey.value(for: $0, timeZone: .autoupdatingCurrent) }
            try require(day ?? dayKey == dayKey, "startsAt is on \(day ?? ""), not on dayKey \(dayKey).")
            try StoreScopedPageLineCommandCoordinator.plan(
                line, from: edit.fields["sortOrder"] == nil ? oldDayKey : nil, dayKey: dayKey, startsAt: startsAt, minutes: line.minutes, in: context
            )
        }
    }

    // MARK: - 2. What repeats

    private func saveRules() throws -> Set<StoreDomainEvent> {
        var events: Set<StoreDomainEvent> = []
        for edit in edits["taskRecurrenceRules"] ?? [] {
            // Back from the trash, and not repeating.
            if edit.before == nil, !edit.isNew, edit.fields["isEnabled"] == .bool(false) { try put("taskRecurrenceRules", only: [edit.id]); continue }
            try refusing("taskRecurrenceRules", edit.id) {
                let (taskID, draft) = try rule(edit), saved = try recurrence.save(draft, templateTaskID: taskID)
                events.formUnion(saved.events)
                noteEnd(saved.endedDay)
            }
        }
        for id in deleted["taskRecurrenceRules"] ?? [] {
            guard let taskID = rows.before["taskRecurrenceRules"]?[id]?["templateTaskID"]?.uuid else { continue }
            try noteEnd(recurrence.save(nil, templateTaskID: taskID).endedDay)
        }
        return events
    }

    /// The goal of a repeating task is that of its latest day too, whose amounts
    /// it is shown with, unless the script gives that day one of its own.
    private func changeGoals() throws {
        let edited = edits["taskQuantityGoals"] ?? [], removed = deleted["taskQuantityGoals"] ?? []
        guard !(edited.isEmpty && removed.isEmpty) else { return }
        try put("taskQuantityGoals", only: Set(edited.filter { $0.before != nil }.map(\.id)))
        let facts = try ledger.tasks.recurrenceFacts(), goals = try ledger.tasks.taskQuantityGoals().latestByID()
        for id in removed {
            guard let taskID = goals[id]?.taskID, facts.isRepeating(taskID), let day = facts.latestOccurrence(of: taskID) else { continue }
            let id = TaskProgressIdentity.quantityGoalID(taskID: day.generatedTaskID)
            if !edited.contains(where: { $0.id == id }) { deleted["taskQuantityGoals"]?.insert(id) }
        }
        for edit in edited {
            // One from the trash with the values it had there only comes back.
            if let old = rows.trashed["taskQuantityGoals"]?[edit.id], old["targetAmount"] == edit.fields["targetAmount"], old["unitLabel"] == edit.fields["unitLabel"] { continue }
            guard let goal = goals[edit.id], let day = facts.isRepeating(goal.taskID) ? facts.latestOccurrence(of: goal.taskID) : nil else { continue }
            let id = TaskProgressIdentity.quantityGoalID(taskID: day.generatedTaskID), old = rows.before["taskQuantityGoals"]?[id]
            guard !edited.contains(where: { $0.id == id }), deleted["taskQuantityGoals"]?.contains(id) != true else { continue }
            let row: Row = ["taskID": day.generatedTaskID.toJSON, "targetAmount": .int(goal.targetAmount), "unitLabel": .string(goal.unitLabel)]
            let fields = goals[id] == nil ? row : row.filter { edit.fields[$0.key] != nil && $0.key != "taskID" }
            edits["taskQuantityGoals", default: []].append(Edit(id: id, before: goals[id] == nil ? nil : old ?? [:], fields: fields, isNew: goals[id] == nil))
            try put("taskQuantityGoals", only: [id])
        }
    }

    private func noteEnd(_ day: EndedRecurrenceDay?) {
        if let day, day.removedOccurrenceID != nil { mergedTaskIDs[day.dayTaskID] = day.templateTaskID }
    }

    private func rule(_ edit: Edit) throws -> (taskID: UUID, draft: TaskRecurrenceDraft) {
        let table = DatabaseSchema.taskRecurrenceRulesTable
        let row = table.schemaDescriptor.defaults.merging(rows.before[table.name]?[edit.id] ?? [:]) { $1 }.merging(edit.fields) { $1 }
        func value<Value: DatabaseColumnValue>(_ field: String) throws -> Value { try Value.fromJSON(row[field] ?? .null, field: field) }
        func require(_ isRight: Bool, _ reason: String) throws { if !isRight { throw refusal(table.name, edit.id, reason) } }
        let taskID: UUID = try value("templateTaskID"), cadence: String = try value("cadence"), weekdays: RecurrenceWeekdays = try value("weekdayMask")
        try require(edit.id == TaskProgressIdentity.recurrenceRuleID(templateTaskID: taskID), "a rule stays with its task and has the id made from it. Leave out id.")
        guard let kind = TaskRecurrenceCadence(rawValue: cadence) else { throw refusal(table.name, edit.id, CommandLineValidation.unknown("cadence", cadence, TaskRecurrenceCadence.self)) }
        let draft = try TaskRecurrenceDraft(
            isEnabled: value("isEnabled"), cadence: kind, interval: value("interval"), weekdayMask: weekdays.mask,
            startDayKey: value("startDayKey"), timeZoneIdentifier: value("timeZoneIdentifier")
        )
        try require(draft.interval >= 1, "interval must be >= 1.")
        try require(kind == .weekly || !edit.sets("weekdayMask") || weekdays.mask == 0, "weekdayMask is only for cadence \"weekly\".")
        try require(draft.isEnabled || Set(edit.fields.keys) == ["isEnabled"], "only a task that repeats has a schedule. Set isEnabled to true as well.")
        return (taskID, draft)
    }

    // MARK: - 3. The task of a day

    private struct Tick {
        let table: String
        let id: UUID
        let isDone: Bool
        /// One that was given stays.
        var date: Date?
        var line: PageLine?

        /// Tasks open before lines are ticked and close after, or a line would
        /// take the tick of its task for its own. Of the lines the earliest day
        /// goes first, as only the last one of a task completes it.
        var order: (Int, String) {
            isDone ? (table == "tasks" ? 3 : 2, line?.dayKey ?? "") : (table == "tasks" ? 0 : 1, "")
        }
    }

    private func complete(_ completions: [CommandLineCommit.Completion]) throws {
        let given = try ["pageLines", "tasks"].flatMap { table in
            try (edits[table] ?? []).filter { $0.sets("completedAt") }.map { edit in
                let date = try refusing(table, edit.id) { try Date?.fromJSON(edit.fields["completedAt"] ?? .null, field: "completedAt") }
                return Tick(table: table, id: current(edit.id), isDone: date != nil, date: date)
            }
        }
        guard !completions.isEmpty || !given.isEmpty else { return }
        let facts = try ledger.tasks.recurrenceFacts(), isDone = try completionLookup()
        // A repeating task and its latest day are one: the last word counts.
        var targets: Set<UUID> = [], change = CompletionChange(), kept: [Tick] = []
        for item in completions.reversed() where targets.insert(item.table == "tasks" ? facts.actionTaskID(for: current(item.id)) : item.id).inserted {
            kept.append(Tick(table: item.table, id: current(item.id), isDone: item.isCompleted))
        }
        var ticks = kept.reversed() + given
        for index in ticks.indices where ticks[index].table == "pageLines" {
            ticks[index].line = try StoreScopedPageLineCommandCoordinator.visibleLine(id: ticks[index].id, context: context)
        }
        var asked: [Tick] = []
        for tick in ticks.sorted(by: { $0.order < $1.order }) {
            let isSo = try isDone(tick.table, tick.id) == tick.isDone
            if tick.isDone || !isSo { asked.append(tick) }
            if isSo, tick.date == nil { continue }
            try refusing(tick.table, tick.id) {
                if tick.table == "tasks" {
                    return try ledger.tasks.setCompletedAt(taskID: facts.actionTaskID(for: tick.id), recurrence: facts, now: now, recordingIn: &change) {
                        tick.isDone ? tick.date ?? $0 ?? now : nil
                    }
                }
                guard let line = tick.line else { return }
                guard line.kind == .task else {
                    guard !tick.isDone else { throw refusal(tick.table, tick.id, "only a task line can be done.") }
                    return line.setCompletedAt(nil, now: now, deviceID: deviceID, recordingIn: &change)
                }
                try StoreScopedPageLineCommandCoordinator.setCompleted(
                    line, isCompleted: tick.isDone, at: tick.date, recurrence: facts, now: now, tasks: ledger.tasks, recordingIn: &change
                )
            }
        }
        // A line and its task can ask for opposite things. Neither is dropped in silence.
        let isDoneNow = try completionLookup()
        for tick in asked where try isDoneNow(tick.table, tick.id) != tick.isDone {
            throw refusal(tick.table, tick.id, "a line of a task and the task itself cannot be ticked and reopened in one script.")
        }
    }

    private func refusePlansOnSkippedDays() throws {
        let edits = (edits["pageLines"] ?? []).filter { edit in
            edit.isNew || ["dayKey", "taskID"].contains(where: edit.sets) || edit.sets("startsAt") && edit.fields["startsAt"] != .null
        }
        guard !edits.isEmpty else { return }
        let lines = try DatabaseSchema.pageLinesTable.fetchWinners(reader: reader).latestByID(), facts = try ledger.tasks.recurrenceFacts()
        for edit in edits {
            guard let line = lines[edit.id], line.projectID == nil, let taskID = line.taskID,
                  let skipped = facts.skippedTaskID(for: taskID, on: line.dayKey), let day = facts.occurrence(ofTask: skipped) else { continue }
            throw refusal("pageLines", edit.id, "its task is skipped on \(day.occurrenceDayKey). First set skippedAt of taskRecurrenceOccurrences (\(day.id.uuidString)) to null.")
        }
    }

    private func skipDays(_ isSkipped: Bool) throws {
        for edit in edits["taskRecurrenceOccurrences"] ?? [] where edit.before != nil && edit.sets("skippedAt") && (edit.fields["skippedAt"] != .null) == isSkipped {
            try refusing("taskRecurrenceOccurrences", edit.id) {
                guard let taskID = rows.before["taskRecurrenceOccurrences"]?[edit.id]?["generatedTaskID"]?.uuid else { return }
                guard mergedTaskIDs[taskID] == nil else { throw refusal("taskRecurrenceOccurrences", edit.id, "this day is the task itself now, which no longer repeats, so it cannot be skipped.") }
                let date = try Date?.fromJSON(edit.fields["skippedAt"] ?? .null, field: "skippedAt")
                _ = try recurrence.setOccurrenceSkipped(taskID: taskID, isSkipped: isSkipped, at: date)
            }
        }
    }

    private func recordTime() throws {
        let edited = edits["segments"] ?? [], runs = edits["pomodoroRuns"] ?? [], owners = edits["sessions"] ?? []
        guard !(edited.isEmpty && runs.isEmpty && owners.isEmpty) else { return }
        for edit in edited where edit.before == nil && edit.fields["sessionID"] ?? .null == .null {
            throw CommandLineError(code: .refused, message: "segments (\(edit.id.uuidString)).sessionID is missing: every record belongs to a session. Use addHistory(), or push a row to db.sessions first and give its id.")
        }
        for table in ["sessions", "segments", "pomodoroRuns"] { try put(table) }
        let rule = try ledger.tasks.recordTaskRule()

        let records = try ledger.time.segments(ids: Set(edited.map(\.id))).latestByID(), limit = CommandLineDate.ceilToMillisecond(Date())
        var names: [UUID: UUID] = [:]
        for edit in edited {
            guard let record = records[edit.id] else { continue }
            if edit.fields["startedAt"] != nil || edit.fields["endedAt"] != nil {
                try checkTime("segments", edit.id, from: record.startedAt, to: record.endedAt, limit: limit)
            }
            if let end = edit.before?["endedAt"], end != .null, record.endedAt == nil {
                throw refusal("segments", edit.id, TimeTrackingRepositoryError.closedSegmentCannotReopen.localizedDescription)
            }
            let name = try refusing("segments", edit.id) { try edit.fields["taskID"].map { try current(UUID.fromJSON($0, field: "taskID")) } ?? record.taskID }
            if let before = edit.before {
                let old = rows.before["segments"]?[edit.id]?["taskID"]?.uuid ?? name
                let oldStart = try before["startedAt"].map { try Date.fromJSON($0, field: "startedAt") } ?? record.startedAt
                guard rule.isAsked(for: name, replacing: old, from: oldStart, to: record.startedAt) else { continue }
            } else {
                // Into a session of its task it goes as it is.
                guard edit.isNew, rows.before["sessions"]?[record.sessionID]?["taskID"] != name.toJSON else { continue }
            }
            names[edit.id] = name
        }
        // A focus that ended is over before its record goes elsewhere.
        try alignSessions(edited, owners: owners)
        do { try StoreScopedSegmentCommandCoordinator.assign(names, rule: rule, in: ledger) }
        catch let error as RecordTaskError {
            throw try refusal("segments", error.segmentID, "cannot go to \"\(RowNames(reader).task(error.taskID) ?? error.taskID.uuidString)\": \(error.localizedDescription)")
        }
        // Whatever task they went to, a name that the script gives stays.
        try ledger.nameSessions(ledger.time.sessions(ids: Set(owners.filter { ($0.isNew || $0.sets("taskID")) && !$0.sets("titleSnapshot") }.map(\.id))))
        try rows.table("sessions").applyUpserts(
            owners.filter { $0.sets("titleSnapshot") }.map { (id: $0.id, after: $0.fields.filter { $0.key == "titleSnapshot" }, isCreateOrRestore: false) },
            protectedIDs: [], at: now, deviceID: deviceID, reader: reader
        )
        try checkSessions(edited, owners: owners)
        try checkRuns(runs, limit: limit)
    }

    private func checkTime(_ table: String, _ id: UUID, from start: Date, to end: Date?, limit: Date) throws {
        switch TrackedTimePolicy.validateWrite(startedAt: start, endedAt: end, now: limit) {
        case .valid: break
        case .invalidRange: throw refusal(table, id, "endedAt must be after startedAt.")
        case .futureTime: throw refusal(table, id, "time cannot be in the future.")
        }
    }

    /// The start and end of a session follow from its records.
    private func updateBounds(records ids: Set<UUID>, sessions: Set<UUID>) throws -> [(session: TimeSession, records: [TimeSegment])] {
        let sessionIDs = try sessions.union(ledger.time.segments(ids: ids).map(\.sessionID))
            .union(ids.compactMap { rows.before["segments"]?[$0]?["sessionID"]?.uuid })
        let records = try Dictionary(grouping: ledger.time.segments(sessionIDs: sessionIDs), by: \.sessionID)
        return try ledger.time.sessions(ids: sessionIDs).map { session in
            let records = records[session.id] ?? []
            if let bounds = ledger.time.bounds(of: records), (session.startedAt, session.endedAt) != bounds { ledger.time.updateBounds(of: session, from: records) }
            return (session, records)
        }
    }

    private func alignSessions(_ edited: [Edit], owners: [Edit]) throws {
        let runs = try ledger.pomodoro.activeRuns(), editedRuns = Set((edits["pomodoroRuns"] ?? []).map(\.id))
        for (session, records) in try updateBounds(records: Set(edited.map(\.id)), sessions: Set(owners.map(\.id))) {
            let wasActive = records.contains { rows.before["segments"]?[$0.id]?["endedAt"] == .null }
            for run in runs where run.sessionID == session.id && !editedRuns.contains(run.id) {
                try StoreScopedSegmentCommandCoordinator.syncPomodoro(run, wasActive: wasActive, endedAt: session.endedAt, in: ledger)
            }
        }
    }

    private func checkSessions(_ edited: [Edit], owners: [Edit]) throws {
        let ownerByID = Dictionary(uniqueKeysWithValues: owners.map { ($0.id, $0) }), named = Set(edited.filter { $0.sets("taskID") || $0.sets("sessionID") }.map(\.id))
        for (session, records) in try updateBounds(records: Set(edited.map(\.id)), sessions: Set(ownerByID.keys)) {
            let owner = ownerByID[session.id]
            for record in records where record.taskID != session.taskID && (owner?.sets("taskID") == true || named.contains(record.id)) {
                throw refusal("segments", record.id, "taskID does not match session \(session.id.uuidString).")
            }
            // A new session may name its times, as long as they are right.
            for (field, date) in [("startedAt", session.startedAt.toJSON), ("endedAt", session.endedAt.toJSON)] {
                guard let given = owner?.fields[field], !CommandLineRows.isEqual(given, date, isDate: true) else { continue }
                throw refusal("sessions", session.id, "\(field) does not match its records. Leave it out, or edit db.segments.")
            }
        }
    }

    private func checkRuns(_ edits: [Edit], limit: Date) throws {
        guard !edits.isEmpty else { return }
        let runs = try ledger.pomodoro.runs().latestByID(), active = try ledger.pomodoro.activeRuns(), finished: [PomodoroState] = [.completed, .cancelled]
        for edit in edits {
            guard let run = runs[edit.id] else { continue }
            func require(_ isRight: Bool, _ reason: String) throws { if !isRight { throw refusal("pomodoroRuns", edit.id, reason) } }
            let old = (rows.before["pomodoroRuns"]?[edit.id]?["state"]?.stringValue).flatMap(PomodoroState.init)
            try require(PomodoroState(rawValue: run.stateRaw) != nil, CommandLineValidation.unknown("state", run.stateRaw, PomodoroState.self))
            try require(old.map(finished.contains) != true || finished.contains(run.state), "a finished Pomodoro cannot run again. Start a new one.")
            try require(!run.isOpen || active.count < 2, "another Pomodoro is running; the app runs one at a time.")
            if edit.sets("taskID") || edit.sets("sessionID"), let id = run.sessionID, let session = try ledger.time.session(id: id) {
                try require(session.taskID == run.taskID, "taskID does not match session \(id.uuidString).")
            }
            try require(min(run.focusSecondsPlanned, run.breakSecondsPlanned, run.longBreakSecondsPlanned ?? 1) >= 1, "planned durations must be >= 1.")
            try require(PomodoroPlan.roundRange.contains(run.targetRounds), "targetRounds must be in \(PomodoroPlan.roundRange).")
            try require((0 ... run.targetRounds).contains(run.completedFocusRounds), "completedFocusRounds must be in 0...\(run.targetRounds).")
            guard edit.sets("startedAt") || edit.sets("endedAt") else { continue }
            try require(run.startedAt != nil || run.endedAt == nil, "endedAt requires startedAt.")
            if let start = run.startedAt { try checkTime("pomodoroRuns", edit.id, from: start, to: run.endedAt, limit: limit) }
        }
    }

    /// An amount goes to the task of the day it is from, as time does.
    private func recordAmounts() throws {
        let edited = edits["taskQuantityEntries"] ?? []
        guard !edited.isEmpty else { return }
        edits["taskQuantityEntries"] = edited.map { edit in
            guard let taskID = (edit.fields["taskID"] ?? edit.before?["taskID"])?.uuid ?? rows.before["taskQuantityEntries"]?[edit.id]?["taskID"]?.uuid else { return edit }
            let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID).toJSON
            return edit.isNew ? Edit(id: edit.id, before: nil, fields: edit.fields.merging(["quantityGoalID": goalID]) { $1 }, isNew: true) : edit
        }
        try put("taskQuantityEntries")
        let rule = try ledger.tasks.recordTaskRule(), entries = try DatabaseSchema.taskQuantityEntriesTable.fetchWinners(reader: reader).latestByID()
        for edit in edited where edit.before != nil || edit.isNew {
            guard let entry = entries[edit.id] else { continue }
            try refusing("taskQuantityEntries", edit.id) {
                try StoreScopedTaskQuantityEntryCommandCoordinator.check(entry.amount, recordedAt: edit.sets("recordedAt") ? entry.recordedAt : nil)
                if edit.before != nil {
                    let old = rows.before["taskQuantityEntries"]?[edit.id]
                    let oldDate = try Date.fromJSON(old?["recordedAt"] ?? .null, field: "recordedAt")
                    guard rule.isAsked(for: entry.taskID, replacing: old?["taskID"]?.uuid ?? entry.taskID, from: oldDate, to: entry.recordedAt) else { return }
                }
                try StoreScopedTaskQuantityEntryCommandCoordinator.assign(entry, rule: rule, in: context)
            }
        }
    }

    // MARK: - 4. Archiving and deleting

    private func archive() throws {
        let archived = (edits["tasks"] ?? []).filter { $0.sets("archivedAt") && $0.fields["archivedAt"] != .null }
        guard !archived.isEmpty else { return }
        try rows.table("tasks").applyUpserts(
            archived.map { (id: $0.id, after: $0.fields.filter { $0.key == "archivedAt" }, isCreateOrRestore: false) },
            protectedIDs: [], at: now, deviceID: deviceID, reader: reader
        )
        let ids = Set(archived.map(\.id))
        try refusingTimers(of: ids, before: "archiving") { try StoreScopedTaskLifecycleCommandCoordinator.validateArchive(taskIDs: ids, tasks: ledger.tasks.allNodes(), in: context) }
    }

    private func refusingTimers(of ids: Set<UUID>, before action: String, _ body: () throws -> Void) throws {
        do { try body() } catch TaskLifecycleMutationError.activeWorkMustStop {
            let branch = try TaskTreeService.withDescendants(ids, childrenByParentID: TaskTreeService.indexes(tasks: ledger.tasks.allNodes()).childrenByParentID)
            let names = try RowNames(reader), running = try context.taskIDsWithActiveWork().intersection(branch).compactMap { names.task($0) }.sorted()
            throw CommandLineError(code: .refused, message: "tasks: stop the timer of \(running.map { "\"\($0)\"" }.joined(separator: ", ")) before \(action).")
        }
    }

    private func delete() throws {
        if let ids = deleted["tasks"], !ids.isEmpty {
            try refusingTimers(of: ids, before: "deleting") { _ = try StoreScopedTaskLifecycleCommandCoordinator.delete(taskIDs: ids, now: now, in: context) }
        }
        let sessions = deleted["sessions"] ?? [], records = deleted["segments"] ?? []
        if !sessions.isEmpty || !records.isEmpty {
            try StoreScopedSegmentCommandCoordinator.delete(ledger.time.segments(sessionIDs: sessions) + ledger.time.segments(ids: records), in: ledger)
        }
        // Rules have been taken care of, and tasks keep what belongs to them.
        let named = deleted.filter { !["tasks", "segments", "taskRecurrenceRules"].contains($0.key) }
        for (name, ids) in named { try rows.table(name).applyDeletes(ids: ids, at: now, deviceID: deviceID, reader: reader) }
        for table in rows.tables where table.name != "segments" {
            try table.deleteRows(of: named, at: now, deviceID: deviceID, reader: reader)
        }
    }
}
