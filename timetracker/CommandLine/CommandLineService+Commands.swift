import Foundation
import SwiftData

/// What has rules in the app goes through the app's commands here, so that a
/// script and a scene do the same. Undo puts the rows back as they were.
@MainActor
extension CommandLineService {
    typealias RowChange = CommandLineCommit.RowChange

    /// The rows as they were, and the changes that were written over them.
    struct Written {
        let upserts: [String: [RowChange]]
        let before: WritableState
        /// The rows that are new, not back from the trash.
        let created: Set<UUID>
        let ledger: LedgerTransaction
        let reader: DatabaseReader

        /// Rows whose `field` was changed, or set in a new row.
        func changes(of field: String, in table: String) -> [RowChange] {
            (upserts[table] ?? []).filter { ch in
                guard let value = ch.after?[field] else { return false }
                return ch.before != nil || (created.contains(ch.id) && value != .null)
            }
        }
    }

    func applyCommands(_ written: Written, completions: [CommandLineCommit.Completion], deviceID: String) throws {
        try checkPlaces(written)
        try fillNewRows(written)
        try planLines(written)
        try assign(written)
        try recordQuantities(written)
        try skipDays(written, deviceID: deviceID)
        try tickRawDates(written, deviceID: deviceID)
        try complete(completions, now: written.ledger.now, deviceID: deviceID, in: written.reader.context)
        for ch in written.changes(of: "state", in: "pomodoroRuns") + written.changes(of: "endedAt", in: "pomodoroRuns") {
            let active = try written.ledger.pomodoro.activeRuns()
            guard active.count > 1, active.contains(where: { $0.id == ch.id }) else { continue }
            throw refusal("pomodoroRuns", ch.id, "another Pomodoro is running; the app runs one at a time.", reader: written.reader)
        }
    }

    func refusal(_ table: String, _ id: UUID, _ reason: String, reader: DatabaseReader) -> CommandLineError {
        let name = try? DatabaseSchema.tables.first { $0.name == table }?.descriptions(of: [id], names: RowNames(reader), reader: reader)[id]
        return CommandLineError(code: .refused, message: "\(table) (\(id.uuidString))\(name.map { " \"\($0)\"" } ?? ""): \(reason)")
    }

    /// Nothing is put into an archived branch, no archived task moves, and none
    /// starts to repeat. What this script archives or brings back is free to.
    private func checkPlaces(_ written: Written) throws {
        let moved = written.changes(of: "parentID", in: "tasks"), lines = written.changes(of: "projectID", in: "pageLines")
        let rules = written.changes(of: "templateTaskID", in: "taskRecurrenceRules").filter { $0.before == nil && $0.after?["isEnabled"] != .bool(false) }
        guard !(moved + lines + rules).isEmpty else { return }
        let nodes = try written.ledger.tasks.allNodes(), visible = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: nodes)
        let rows = written.before["tasks"] ?? [:]
        func isHidden(_ id: UUID?) -> Bool {
            guard let id, rows[id] != nil, !visible.contains(id) else { return false }
            var next: UUID? = id, seen: Set<UUID> = []
            while let id = next, seen.insert(id).inserted, let row = rows[id] {
                if row["archivedAt"] != .null { return true }
                next = row["parentID"]?.uuid
            }
            return false
        }
        for ch in moved {
            if ch.before != nil, rows[ch.id]?["archivedAt"] != .null, nodes.contains(where: { $0.id == ch.id && $0.isArchivedForLifecycle }) {
                throw refusal("tasks", ch.id, TaskLifecycleMutationError.archivedCannotMove.localizedDescription, reader: written.reader)
            }
        }
        for (table, field, changes) in [("tasks", "parentID", moved), ("pageLines", "projectID", lines)] {
            for ch in changes where isHidden(ch.after?[field]?.uuid) {
                throw refusal(table, ch.id, TaskLifecycleMutationError.parentUnavailable.localizedDescription, reader: written.reader)
            }
        }
        for ch in rules where isHidden(ch.after?["templateTaskID"]?.uuid) {
            throw refusal("taskRecurrenceRules", ch.id, TaskRecurrenceMutationError.templateUnavailable.localizedDescription, reader: written.reader)
        }
    }

    /// What the app adds by itself: the task that was running to an inbox item,
    /// and the name of its task to a session.
    private func fillNewRows(_ written: Written) throws {
        let named = (written.upserts["inboxItems"] ?? []).filter { $0.after?["title"] != nil }
        if !named.isEmpty {
            let items = try DatabaseSchema.inboxItemsTable.fetchWinners(reader: written.reader).latestByID()
            let running = try StoreScopedInboxCommandCoordinator(session: session).trackedTaskID(at: written.ledger.now, context: written.reader.context)
            for ch in named {
                items[ch.id]?.suggestionRevisionID = UUID()
                if written.created.contains(ch.id), ch.after?["trackedTaskID"] == nil { items[ch.id]?.trackedTaskID = running }
            }
        }
        let owners = (written.upserts["sessions"] ?? []).filter { written.created.contains($0.id) && $0.after?["titleSnapshot"] ?? .null == .null }.map(\.id)
        guard !owners.isEmpty else { return }
        let taskByID = try written.ledger.tasks.allNodes().latestByID()
        for owner in try written.ledger.time.sessions(ids: Set(owners)) { owner.titleSnapshot = taskByID[owner.taskID]?.title }
    }

    /// Plans lines as the app does: on another day a line goes last and keeps its
    /// time of day, and one with a time takes as long as its task.
    private func planLines(_ written: Written) throws {
        let changes = (written.upserts["pageLines"] ?? []).filter { $0.before != nil || written.created.contains($0.id) }
        let lines = try changes.isEmpty ? [:] : DatabaseSchema.pageLinesTable.fetchWinners(reader: written.reader).latestByID()
        for ch in changes {
            guard let line = lines[ch.id], line.deletedAt == nil else { continue }
            let asked = Set((ch.after ?? [:]).keys)
            // Only a task line has a task, and only a step has a tick of its own.
            if line.kind != .task, line.taskID != nil {
                if asked.contains("kind") { line.taskID = nil } else { line.kind = .task }
            }
            if line.kind == .task, asked.contains("text"), !line.hasCustomStep { line.completedAt = nil }
            if line.projectID == nil, line.kind == .task, line.taskID == nil, !asked.isDisjoint(with: ["kind", "taskID"]) {
                throw refusal("pageLines", ch.id, "a task line needs a task.", reader: written.reader)
            }
            if line.kind != .task, let startsAt = ch.after?["startsAt"], startsAt != .null {
                throw refusal("pageLines", ch.id, "only a task line can have a time.", reader: written.reader)
            }
            guard line.projectID == nil, !asked.isDisjoint(with: ["dayKey", "startsAt", "minutes"]),
                  line.minutes.map((1 ... TaskEstimatePolicy.minuteRange.upperBound).contains) ?? true else { continue }
            let dayKey = line.dayKey
            var startsAt = line.startsAt
            if let old = ch.before?["dayKey"]?.stringValue {
                if ch.after?["sortOrder"] == nil { line.dayKey = old }
                if ch.after?["startsAt"] == nil, let time = startsAt, let day = TaskRecurrenceDayKey.date(from: dayKey, timeZone: .current) {
                    startsAt = TimelineDateMath.movingTimeOfDay(time, toDay: day)
                }
            }
            try StoreScopedPageLineCommandCoordinator.plan(line, dayKey: dayKey, startsAt: startsAt, minutes: line.minutes, in: written.reader.context)
        }
    }

    /// Gives records to their tasks as the app's editors do. What comes back from
    /// the trash, or into a session of its task, keeps the one it names.
    private func assign(_ written: Written) throws {
        let changeByID = Dictionary(uniqueKeysWithValues: (written.upserts["segments"] ?? []).map { ($0.id, $0) })
        guard !changeByID.isEmpty else { return }
        let ledger = written.ledger, rule = try ledger.tasks.recordTaskRule()
        var names: [UUID: UUID] = [:]
        for record in try ledger.time.segments(ids: Set(changeByID.keys)) {
            guard let ch = changeByID[record.id] else { continue }
            let name = try ch.after?["taskID"].map { try UUID.fromJSON($0, field: "taskID") } ?? record.taskID
            if let before = ch.before {
                if let end = before["endedAt"], end != .null, record.endedAt == nil {
                    throw refusal("segments", ch.id, TimeTrackingRepositoryError.closedSegmentCannotReopen.localizedDescription, reader: written.reader)
                }
                let old = written.before["segments"]?[ch.id]?["taskID"]?.uuid ?? name
                let oldStart = try before["startedAt"].map { try Date.fromJSON($0, field: "startedAt") } ?? record.startedAt
                guard rule.isAsked(for: name, replacing: old, from: oldStart, to: record.startedAt) else { continue }
            } else {
                guard written.created.contains(ch.id), written.before["sessions"]?[record.sessionID]?["taskID"] != name.toJSON else { continue }
            }
            names[record.id] = name
        }
        do { try StoreScopedSegmentCommandCoordinator.assign(names, rule: rule, in: ledger) }
        catch let error as RecordTaskError {
            let task = try RowNames(written.reader).task(error.taskID) ?? error.taskID.uuidString
            throw refusal("segments", error.segmentID, "cannot go to \"\(task)\": \(error.localizedDescription)", reader: written.reader)
        }
    }

    /// An amount goes to the task of the day it is from, as time does.
    private func recordQuantities(_ written: Written) throws {
        let changeByID = Dictionary(uniqueKeysWithValues: (written.upserts["taskQuantityEntries"] ?? []).map { ($0.id, $0) })
        guard !changeByID.isEmpty else { return }
        let rule = try written.ledger.tasks.recordTaskRule()
        for entry in try DatabaseSchema.taskQuantityEntriesTable.fetchWinners(reader: written.reader) where entry.deletedAt == nil {
            // One that names the goal of another task is refused later.
            guard let ch = changeByID[entry.id],
                  ch.after?["quantityGoalID"] == nil || entry.quantityGoalID == TaskProgressIdentity.quantityGoalID(taskID: entry.taskID)
            else { continue }
            if let before = ch.before {
                let oldDate = try before["recordedAt"].map { try Date.fromJSON($0, field: "recordedAt") } ?? entry.recordedAt
                guard rule.isAsked(for: entry.taskID, replacing: before["taskID"]?.uuid ?? entry.taskID, from: oldDate, to: entry.recordedAt) else { continue }
            } else if !written.created.contains(ch.id) { continue }
            do { try StoreScopedTaskQuantityEntryCommandCoordinator.assign(entry, rule: rule, in: written.reader.context) }
            catch { throw refusal("taskQuantityEntries", ch.id, error.localizedDescription, reader: written.reader) }
        }
    }

    private func skipDays(_ written: Written, deviceID: String) throws {
        let changes = written.changes(of: "skippedAt", in: "taskRecurrenceOccurrences").filter { $0.before != nil }
        guard !changes.isEmpty else { return }
        let days = try DatabaseSchema.taskRecurrenceOccurrencesTable.fetchWinners(reader: written.reader).latestByID()
        for ch in changes {
            guard let day = days[ch.id] else { continue }
            let isSkipped = day.skippedAt != nil
            day.skippedAt = try Date?.fromJSON(ch.before?["skippedAt"] ?? .null, field: "skippedAt")
            do {
                _ = try TaskRecurrenceService(context: written.reader.context, deviceID: deviceID, now: written.ledger.now)
                    .setOccurrenceSkipped(taskID: day.generatedTaskID, isSkipped: isSkipped)
            } catch { throw refusal("taskRecurrenceOccurrences", ch.id, error.localizedDescription, reader: written.reader) }
        }
    }

    /// `completedAt` written into a row does what the tick does: a repeating task
    /// is done on its latest day, and a line without a step with its task.
    private func tickRawDates(_ written: Written, deviceID: String) throws {
        let lines = written.changes(of: "completedAt", in: "pageLines"), tasks = written.changes(of: "completedAt", in: "tasks").filter { $0.before != nil }
        guard !(lines + tasks).isEmpty else { return }
        let repository = SwiftDataTaskRepository(context: written.reader.context, deviceID: deviceID), facts = try repository.recurrenceFacts()
        func before(_ ch: RowChange) throws -> Date? { try Date?.fromJSON(ch.before?["completedAt"] ?? .null, field: "completedAt") }
        for ch in tasks where facts.isRepeating(ch.id) {
            guard let task = try repository.task(id: ch.id) else { continue }
            let date = task.completedAt
            var change = CompletionChange()
            task.completedAt = try before(ch)
            try repository.setCompletedAt(taskID: facts.actionTaskID(for: ch.id), now: written.ledger.now, recordingIn: &change) { _ in date }
        }
        var ticks: [CommandLineCommit.Completion] = []
        for ch in lines {
            guard let line = try StoreScopedPageLineCommandCoordinator.visibleLine(id: ch.id, context: written.reader.context) else { continue }
            ticks.append(.init(table: "pageLines", id: ch.id, isCompleted: line.completedAt != nil))
            line.completedAt = try before(ch)
        }
        try complete(ticks, now: written.ledger.now, deviceID: deviceID, in: written.reader.context)
    }

    private func complete(_ completions: [CommandLineCommit.Completion], now: Date, deviceID: String, in context: ModelContext) throws {
        guard !completions.isEmpty else { return }
        let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID), facts = try tasks.recurrenceFacts()
        var change = CompletionChange()
        for item in completions {
            if item.table == "tasks" {
                try tasks.setCompletedAt(taskID: facts.actionTaskID(for: item.id), now: now, recordingIn: &change) { item.isCompleted ? $0 ?? now : nil }
            } else if let line = try StoreScopedPageLineCommandCoordinator.visibleLine(id: item.id, context: context), line.kind == .task {
                try StoreScopedPageLineCommandCoordinator.setCompleted(line, isCompleted: item.isCompleted, recurrence: facts, now: now, tasks: tasks, recordingIn: &change)
            } else if item.isCompleted {
                throw CommandLineError(code: .refused, message: "pageLines (\(item.id.uuidString)): only a task line can be done.")
            }
        }
    }
}
