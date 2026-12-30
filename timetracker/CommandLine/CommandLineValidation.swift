import Foundation
import SwiftData

/// Post-mutation validation for `CommandLineService`, run inside the same
/// transaction right before `save()` so any violation rolls back the entire batch.
/// Only checks fields modified by this commit; pre-existing iCloud orphans or
/// stale preference IDs are ignored.
@MainActor
enum CommandLineValidation {
    struct Context {
        let upsertedIDs: [String: Set<UUID>]
        let upsertedFields: [String: [UUID: Set<String>]]
        let preArchivedTaskIDs: Set<UUID>
        let prePreferences: [UUID: [String: JSONValue]]
        let preGoals: [UUID: [String: JSONValue]]
        let now: Date
    }

    static func validate(_ v: Context, reader: DatabaseReader) throws {
        let context = reader.context
        let tables = DatabaseSchema.tables
        let tableByName = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
        var liveIDCache: [String: Set<UUID>] = [:]
        func liveIDs(_ name: String) throws -> Set<UUID> {
            if let cached = liveIDCache[name] { return cached }
            let ids = try tableByName[name]!.liveIDs(reader: reader)
            liveIDCache[name] = ids
            return ids
        }
        func live<M>(_ t: DatabaseTable<M>) throws -> [M] { try t.fetchWinners(reader: reader).filter { $0.deletedAt == nil } }
        func touched(_ table: String) -> Set<UUID> { v.upsertedIDs[table] ?? [] }
        func fields(_ table: String, _ id: UUID) -> Set<String> { v.upsertedFields[table]?[id] ?? [] }

        // 1. Schema-driven foreign-key (winners, modified fields only) & uniqueness checks (deduplicated).
        for table in tables {
            let ids = touched(table.name)
            guard !ids.isEmpty else { continue }
            try table.checkReferences(upsertedIDs: ids, upsertedFields: v.upsertedFields[table.name] ?? [:], liveIDsFor: liveIDs, reader: reader)
            if table.hasLogicalKey { try table.checkUnique(touchedIDs: ids, reader: reader) }
        }

        var cachedTasks: ([TaskNode], [UUID: TaskNode])?
        func loadTasks() throws -> ([TaskNode], [UUID: TaskNode]) {
            if let c = cachedTasks { return c }
            let t = try live(DatabaseSchema.tasksTable)
            let pair = (t, Dictionary(uniqueKeysWithValues: t.map { ($0.id, $0) }))
            cachedTasks = pair
            return pair
        }

        // 2. Tasks: estimate range, parent cycles, archive/unarchive (shared with App).
        let touchedTasks = touched("tasks")
        if !touchedTasks.isEmpty {
            let (tasks, taskByID) = try loadTasks()
            for task in tasks where touchedTasks.contains(task.id) {
                let f = fields("tasks", task.id)
                if f.contains("estimatedSeconds"), let sec = task.estimatedSeconds {
                    try require((1 ... TaskEstimatePolicy.maximumSeconds).contains(sec), "tasks", task.id, "estimatedSeconds must be in 1...\(TaskEstimatePolicy.maximumSeconds)")
                }
                if f.contains("startDayKey"), let day = task.startDayKey { try require(TaskRecurrenceDayKey.isCanonical(day), "tasks", task.id, "startDayKey must be YYYY-MM-DD") }
                if f.contains("parentID") {
                    var visited: Set<UUID> = [task.id], cursor = task.parentID
                    while let pid = cursor {
                        try require(visited.insert(pid).inserted, "tasks", task.id, "parentID creates a cycle")
                        cursor = taskByID[pid]?.parentID
                    }
                }
                if !v.preArchivedTaskIDs.contains(task.id), task.isArchivedForLifecycle {
                    try wrapRefusal("tasks", task.id) { try StoreScopedTaskLifecycleCommandCoordinator.validateArchive(taskIDs: [task.id], tasks: tasks, in: context) }
                } else if v.preArchivedTaskIDs.contains(task.id), !task.isArchivedForLifecycle {
                    try wrapRefusal("tasks", task.id) { try StoreScopedTaskLifecycleCommandCoordinator.validateUnarchive(taskID: task.id, tasks: tasks) }
                }
            }
        }

        // 3. Root-only category assignments.
        let touchedAssigns = touched("taskCategoryAssignments")
        let reparentedTasks = touchedTasks.filter { fields("tasks", $0).contains("parentID") }
        if !touchedAssigns.isEmpty || !reparentedTasks.isEmpty {
            let (_, taskByID) = try loadTasks()
            for row in try live(DatabaseSchema.taskCategoryAssignmentsTable) where touchedAssigns.contains(row.id) || reparentedTasks.contains(row.taskID) {
                if let task = taskByID[row.taskID] { try require(task.parentID == nil, "taskCategoryAssignments", row.id, "only root tasks can have a category assignment") }
            }
        }

        // 4. Sessions, segments (task match, tracked time, ≤1 running timer per task), Pomodoro runs.
        let touchedSessions = touched("sessions"), touchedSegments = touched("segments"), touchedRuns = touched("pomodoroRuns")
        if !touchedSessions.isEmpty || !touchedSegments.isEmpty || !touchedRuns.isEmpty {
            let (_, taskByID) = try loadTasks()
            let segsNeedSession = touchedSegments.contains { !fields("segments", $0).isDisjoint(with: ["taskID", "sessionID"]) }
            let sessions = try (!touchedSessions.isEmpty || !touchedRuns.isEmpty || segsNeedSession) ? live(DatabaseSchema.sessionsTable) : []
            let sessionByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
            for s in sessions where touchedSessions.contains(s.id) && fields("sessions", s.id).contains("source") {
                try require(TimeSessionSource(rawValue: s.sourceRaw) != nil, "sessions", s.id, unknown("source", s.sourceRaw, TimeSessionSource.self))
            }
            let sessionsWithTaskEdit = touchedSessions.filter { fields("sessions", $0).contains("taskID") }
            if !touchedSegments.isEmpty || !sessionsWithTaskEdit.isEmpty {
                let liveSegs = try live(DatabaseSchema.segmentsTable)
                var touchedOpenTasks: Set<UUID> = []
                for seg in liveSegs {
                    if touchedSegments.contains(seg.id) {
                        let f = fields("segments", seg.id)
                        if f.contains("taskID") || f.contains("sessionID"), let s = sessionByID[seg.sessionID] {
                            try require(seg.taskID == s.taskID, "segments", seg.id, "taskID does not match session \(s.id.uuidString)")
                        }
                        if f.contains("source") { try require(TimeSessionSource(rawValue: seg.sourceRaw) != nil, "segments", seg.id, unknown("source", seg.sourceRaw, TimeSessionSource.self)) }
                        if f.contains("startedAt") || f.contains("endedAt") {
                            try checkTrackedTime("segments", seg.id, taskName: taskByID[seg.taskID]?.title, startedAt: seg.startedAt, endedAt: seg.endedAt, now: v.now)
                        }
                        if seg.endedAt == nil { touchedOpenTasks.insert(seg.taskID) }
                    } else if sessionsWithTaskEdit.contains(seg.sessionID), let s = sessionByID[seg.sessionID] {
                        try require(seg.taskID == s.taskID, "segments", seg.id, "taskID does not match session \(s.id.uuidString)")
                    }
                }
                if !touchedOpenTasks.isEmpty {
                    for (tid, segs) in Dictionary(grouping: liveSegs.filter { $0.endedAt == nil && touchedOpenTasks.contains($0.taskID) }, by: \.taskID) where segs.count > 1 {
                        throw CommandLineError(code: .refused, message: "segments \"\(taskByID[tid]?.title ?? String(tid.uuidString.prefix(8)))\": task already has a running timer.")
                    }
                }
            }
            for run in try touchedRuns.isEmpty ? [] : live(DatabaseSchema.pomodoroRunsTable) where touchedRuns.contains(run.id) {
                let f = fields("pomodoroRuns", run.id)
                if f.contains("sessionID") || f.contains("taskID"), let sid = run.sessionID, let s = sessionByID[sid] {
                    try require(s.taskID == run.taskID, "pomodoroRuns", run.id, "taskID does not match session \(sid.uuidString)")
                }
                try require(PomodoroState(rawValue: run.stateRaw) != nil, "pomodoroRuns", run.id, unknown("state", run.stateRaw, PomodoroState.self))
                try require(run.focusSecondsPlanned >= 1 && run.breakSecondsPlanned >= 1, "pomodoroRuns", run.id, "planned durations must be >= 1")
                if let lb = run.longBreakSecondsPlanned { try require(lb >= 1, "pomodoroRuns", run.id, "longBreakSecondsPlanned must be >= 1") }
                try require(PomodoroPlan.roundRange.contains(run.targetRounds), "pomodoroRuns", run.id, "targetRounds must be in \(PomodoroPlan.roundRange)")
                try require((0 ... run.targetRounds).contains(run.completedFocusRounds), "pomodoroRuns", run.id, "completedFocusRounds must be in 0...\(run.targetRounds)")
                if f.contains("startedAt") || f.contains("endedAt") {
                    if let start = run.startedAt { try checkTrackedTime("pomodoroRuns", run.id, taskName: taskByID[run.taskID]?.title, startedAt: start, endedAt: run.endedAt, now: v.now) }
                    else { try require(run.endedAt == nil, "pomodoroRuns", run.id, "endedAt requires startedAt") }
                }
            }
        }

        // 5. Preferences (validate only newly added task IDs; PomodoroPlans uses App's normalizedMinute).
        let touchedPrefs = touched("syncedPreferences")
        if !touchedPrefs.isEmpty {
            for pref in try reader.rows(SyncedPreference.self).deduplicatedByID() where pref.deletedAt == nil && touchedPrefs.contains(pref.id) {
                try validatePreference(pref, preValue: v.prePreferences[pref.id]?["value"], liveTaskIDs: liveIDs("tasks"))
            }
        }

        // 6. Recurrence rules & occurrences (active task cannot become daily).
        let touchedRules = touched("taskRecurrenceRules"), touchedOccs = touched("taskRecurrenceOccurrences")
        if !touchedRules.isEmpty || !touchedOccs.isEmpty {
            let rules = try live(DatabaseSchema.taskRecurrenceRulesTable), ruleByID = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
            let occs = try live(DatabaseSchema.taskRecurrenceOccurrencesTable), generatedIDs = Set(occs.map(\.generatedTaskID))
            let activeWork = try touchedRules.isEmpty ? [] : context.taskIDsWithActiveWork()
            for rule in rules where touchedRules.contains(rule.id) {
                try require(TaskRecurrenceCadence(rawValue: rule.cadenceRaw) != nil, "taskRecurrenceRules", rule.id, unknown("cadence", rule.cadenceRaw, TaskRecurrenceCadence.self))
                try require(TaskRecurrenceDayKey.isCanonical(rule.startDayKey), "taskRecurrenceRules", rule.id, "startDayKey must be YYYY-MM-DD")
                try require(rule.interval >= 1, "taskRecurrenceRules", rule.id, "interval must be >= 1")
                try require((0 ... 127).contains(rule.weekdayMask), "taskRecurrenceRules", rule.id, "weekdayMask must be in 0...127")
                try require(TimeZone(identifier: rule.timeZoneIdentifier) != nil, "taskRecurrenceRules", rule.id, "unknown timeZoneIdentifier \"\(rule.timeZoneIdentifier)\"")
                try require(!generatedIDs.contains(rule.templateTaskID), "taskRecurrenceRules", rule.id, "generated daily occurrence cannot have a recurrence rule")
                try require(!rule.isEnabled || !activeWork.contains(rule.templateTaskID), "taskRecurrenceRules", rule.id, TaskRecurrenceMutationError.templateHasActiveWork.localizedDescription)
            }
            for occ in occs where touchedOccs.contains(occ.id) {
                if let rule = ruleByID[occ.ruleID] { try require(rule.templateTaskID == occ.templateTaskID, "taskRecurrenceOccurrences", occ.id, "templateTaskID does not match rule") }
                try require(TaskRecurrenceDayKey.isCanonical(occ.occurrenceDayKey), "taskRecurrenceOccurrences", occ.id, "occurrenceDayKey must be YYYY-MM-DD")
                try require(TimeZone(identifier: occ.timeZoneIdentifier) != nil, "taskRecurrenceOccurrences", occ.id, "unknown timeZoneIdentifier \"\(occ.timeZoneIdentifier)\"")
            }
        }

        // 7. Quantity goals & entries (unitLabel locked while active entries exist, shared with App).
        let touchedGoals = touched("taskQuantityGoals"), touchedEntries = touched("taskQuantityEntries")
        if !touchedGoals.isEmpty || !touchedEntries.isEmpty {
            let goals = try live(DatabaseSchema.taskQuantityGoalsTable), goalByID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
            let entries = try live(DatabaseSchema.taskQuantityEntriesTable), goalsWithEntries = Set(entries.map(\.quantityGoalID))
            for goal in goals where touchedGoals.contains(goal.id) {
                try require(TaskQuantityPolicy.valueRange.contains(goal.targetAmount), "taskQuantityGoals", goal.id, "targetAmount must be in \(TaskQuantityPolicy.valueRange)")
                if fields("taskQuantityGoals", goal.id).contains("unitLabel"),
                   let oldUnit = v.preGoals[goal.id]?["unitLabel"]?.stringValue,
                   TaskDraftProgressMutationService.unitChangeWouldReinterpretProgress(
                       oldUnitLabel: oldUnit, newUnitLabel: goal.unitLabel, hasActiveEntries: goalsWithEntries.contains(goal.id)
                   )
                {
                    throw refuse("taskQuantityGoals", goal.id, TaskProgressDraftMutationError.unitChangeRequiresProgressReset.localizedDescription)
                }
            }
            for entry in entries where touchedEntries.contains(entry.id) {
                if let goal = goalByID[entry.quantityGoalID] { try require(goal.taskID == entry.taskID, "taskQuantityEntries", entry.id, "taskID does not match quantity goal") }
                try require(TaskQuantityPolicy.valueRange.contains(entry.amount), "taskQuantityEntries", entry.id, "amount must be in \(TaskQuantityPolicy.valueRange)")
            }
        }

        // 8. Page lines (a line belongs to a project or to a calendar day).
        let touchedLines = touched("pageLines")
        for line in try touchedLines.isEmpty ? [] : live(DatabaseSchema.pageLinesTable) where touchedLines.contains(line.id) {
            if line.projectID == nil { try require(TaskRecurrenceDayKey.isCanonical(line.dayKey), "pageLines", line.id, "dayKey must be YYYY-MM-DD") }
            if line.projectID == nil, let startsAt = line.startsAt, !fields("pageLines", line.id).isDisjoint(with: ["dayKey", "startsAt"]) {
                let day = TaskRecurrenceDayKey.value(for: startsAt, timeZone: .autoupdatingCurrent)
                try require(day == line.dayKey, "pageLines", line.id, "startsAt is on \(day), not on dayKey \(line.dayKey)")
            }
            try require(PageLineKind(rawValue: line.kindRaw) != nil, "pageLines", line.id, unknown("kind", line.kindRaw, PageLineKind.self))
            if let minutes = line.minutes { try require((1 ... TaskEstimatePolicy.minuteRange.upperBound).contains(minutes), "pageLines", line.id, "minutes must be in 1...\(TaskEstimatePolicy.minuteRange.upperBound)") }
        }
    }

    // MARK: - Helpers

    private static func checkTrackedTime(_ table: String, _ id: UUID, taskName: String?, startedAt: Date, endedAt: Date?, now: Date) throws {
        let label = taskName.map { "\(table) \"\($0)\"" } ?? "\(table) (\(String(id.uuidString.prefix(8))))"
        let startText = CommandLineDate.short(CommandLineDate.format(startedAt))
        let endText = endedAt.map { CommandLineDate.short(CommandLineDate.format($0)) }
        switch TrackedTimePolicy.validateWrite(startedAt: startedAt, endedAt: endedAt, now: now) {
        case .valid: break
        case .invalidRange: throw CommandLineError(code: .refused, message: "\(label): endedAt (\(endText ?? "null")) must be after startedAt (\(startText)).")
        case .futureTime: throw CommandLineError(code: .refused, message: "\(label): time (\(endText ?? startText)) cannot be in the future.")
        }
    }

    private static func validatePreference(_ pref: SyncedPreference, preValue: JSONValue?, liveTaskIDs: Set<UUID>) throws {
        guard let key = AppPreferenceKey(rawValue: pref.key) else { throw refuse("syncedPreferences", pref.id, "unknown preference key \"\(pref.key)\"") }
        let data = Data(pref.valueJSON.utf8)
        let value: JSONValue
        do { value = try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw refuse("syncedPreferences", pref.id, "value is not valid JSON") }
        switch key {
        case .todayHeatmapPeriod:
            try require(value.stringValue.flatMap(ActivityHeatmapPeriod.init(rawValue:)) != nil, "syncedPreferences", pref.id, "invalid \(key.rawValue)")
        case .quickStartTaskIDs, .todayHeatmapTaskIDs:
            let limit = key == .quickStartTaskIDs ? AppPreferenceValueSanitizer.maximumQuickStartTaskCount : AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount
            guard let array = value.arrayValue else { throw refuse("syncedPreferences", pref.id, "\(key.rawValue) requires an array of task UUIDs") }
            try require(array.count <= limit, "syncedPreferences", pref.id, "\(key.rawValue) accepts at most \(limit) IDs")
            let existingIDs = Set((preValue?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) })
            for el in array {
                guard let id = el.stringValue.flatMap(UUID.init(uuidString:)) else { throw refuse("syncedPreferences", pref.id, "\(key.rawValue) contains invalid UUID") }
                if !existingIDs.contains(id) { try require(liveTaskIDs.contains(id), "syncedPreferences", pref.id, "\(key.rawValue) references missing or deleted task \(id.uuidString)") }
            }
        case .pomodoroPlans:
            guard let array = value.arrayValue else { throw refuse("syncedPreferences", pref.id, "PomodoroPlans requires an array") }
            try require(array.count <= AppPreferenceValueSanitizer.maximumPomodoroPlanCount, "syncedPreferences", pref.id, "PomodoroPlans accepts at most \(AppPreferenceValueSanitizer.maximumPomodoroPlanCount) plans")
            do { _ = try JSONDecoder().decode([PomodoroPlan].self, from: data) }
            catch { throw refuse("syncedPreferences", pref.id, "PomodoroPlans could not be decoded") }
            for item in array {
                guard case let .object(obj) = item else { throw refuse("syncedPreferences", pref.id, "each PomodoroPlan must be an object") }
                for f in ["focusMinutes", "shortBreakMinutes", "longBreakMinutes"] where obj[f] != nil {
                    try require(obj[f]?.intValue.map { PomodoroPlan.normalizedMinute($0) == $0 } == true, "syncedPreferences", pref.id, "PomodoroPlan.\(f) must be one of \(PomodoroPlan.minuteOptions)")
                }
                if let raw = obj["rounds"] { try require(raw.intValue.map(PomodoroPlan.roundRange.contains) == true, "syncedPreferences", pref.id, "PomodoroPlan.rounds must be in \(PomodoroPlan.roundRange)") }
            }
        }
    }

    private static func unknown<Value: CaseIterable & RawRepresentable<String>>(_ field: String, _ raw: String, _: Value.Type) -> String {
        "unknown \(field) \"\(raw)\"; use \(Value.allCases.map(\.rawValue).joined(separator: ", "))"
    }

    private static func wrapRefusal(_ table: String, _ id: UUID, _ body: () throws -> Void) throws {
        do { try body() } catch { throw refuse(table, id, error.localizedDescription) }
    }

    private static func require(_ ok: Bool, _ table: String, _ id: UUID, _ reason: String) throws {
        if !ok { throw refuse(table, id, reason) }
    }

    private static func refuse(_ table: String, _ id: UUID, _ reason: String) -> CommandLineError {
        CommandLineError(code: .refused, message: "\(table) (\(id.uuidString)): \(reason).")
    }
}
