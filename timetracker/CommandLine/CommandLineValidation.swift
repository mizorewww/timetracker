import Foundation
import SwiftData

/// Post-mutation validation for `CommandLineService`, run inside the same
/// transaction right before `save()` so any violation rolls back the entire batch.
@MainActor
enum CommandLineValidation {
    struct Context {
        let upsertedIDs: [String: Set<UUID>]
        let upsertedFields: [String: [UUID: Set<String>]]
        let deletedTables: Set<String>
        let newlyArchivedTaskIDs: Set<UUID>
        let unarchivedTaskIDs: Set<UUID>
        let affectedSessionIDs: Set<UUID>
        let now: Date
    }

    static func validate(_ v: Context, in context: ModelContext) throws {
        func live<M>(_ t: DatabaseTable<M>, deduplicated: Bool = false) throws -> [M] {
            try (deduplicated ? t.fetchDeduplicated(context: context) : t.fetchWinners(context: context)).filter { $0.deletedAt == nil }
        }
        let tasks = try live(DatabaseSchema.tasksTable)
        let categories = try live(DatabaseSchema.taskCategoriesTable)
        let assignments = try live(DatabaseSchema.taskCategoryAssignmentsTable, deduplicated: true)
        let sessions = try live(DatabaseSchema.sessionsTable)
        let segments = try live(DatabaseSchema.segmentsTable)
        let pomodoroRuns = try live(DatabaseSchema.pomodoroRunsTable)
        let countdowns = try live(DatabaseSchema.countdownEventsTable)
        let allPreferences = try context.fetch(FetchDescriptor<SyncedPreference>()).deduplicatedByID().filter { $0.deletedAt == nil }
        let checklistItems = try live(DatabaseSchema.checklistItemsTable)
        let checklistVisuals = try live(DatabaseSchema.checklistItemVisualsTable, deduplicated: true)
        let inboxItems = try live(DatabaseSchema.inboxItemsTable)
        let recurrenceRules = try live(DatabaseSchema.taskRecurrenceRulesTable, deduplicated: true)
        let recurrenceOccurrences = try live(DatabaseSchema.taskRecurrenceOccurrencesTable, deduplicated: true)
        let quantityGoals = try live(DatabaseSchema.taskQuantityGoalsTable, deduplicated: true)
        let quantityEntries = try live(DatabaseSchema.taskQuantityEntriesTable)
        let pageLines = try live(DatabaseSchema.pageLinesTable)

        let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let sessionByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        let checklistByID = Dictionary(uniqueKeysWithValues: checklistItems.map { ($0.id, $0) })
        let ruleByID = Dictionary(uniqueKeysWithValues: recurrenceRules.map { ($0.id, $0) })
        let goalByID = Dictionary(uniqueKeysWithValues: quantityGoals.map { ($0.id, $0) })

        // Logical key uniqueness
        try checkUnique("taskCategoryAssignments", assignments, "taskID", v) { $0.taskID.uuidString }
        try checkUnique("syncedPreferences", allPreferences, "key", v) { $0.key }
        try checkUnique("checklistItemVisuals", checklistVisuals, "checklistItemID", v) { $0.checklistItemID.uuidString }
        try checkUnique("taskRecurrenceRules", recurrenceRules, "templateTaskID", v) { $0.templateTaskID.uuidString }
        try checkUnique("taskRecurrenceOccurrences", recurrenceOccurrences, "ruleID+occurrenceDayKey", v) { "\($0.ruleID.uuidString)|\($0.occurrenceDayKey)" }
        try checkUnique("taskQuantityGoals", quantityGoals, "taskID", v) { $0.taskID.uuidString }

        // Tasks
        let touchedTasks = v.upsertedIDs["tasks"] ?? []
        for task in tasks where touchedTasks.contains(task.id) || v.deletedTables.contains("tasks") {
            let fields = v.upsertedFields["tasks"]?[task.id] ?? []
            if touchedTasks.contains(task.id) {
                try require(!UserText.singleLine(task.title).isEmpty, "tasks", task.id, "title must not be empty")
                try require(task.sortOrder.isFinite, "tasks", task.id, "sortOrder must be finite")
                if let sec = task.estimatedSeconds {
                    try require((1 ... TaskEstimatePolicy.maximumSeconds).contains(sec), "tasks", task.id, "estimatedSeconds must be in 1...\(TaskEstimatePolicy.maximumSeconds)")
                }
                try checkVisual(color: fields.contains("colorHex") ? task.colorHex : nil, icon: fields.contains("iconName") ? task.iconName : nil, table: "tasks", id: task.id)
                var visited: Set<UUID> = [task.id], cursor = task.parentID
                while let pid = cursor {
                    try require(visited.insert(pid).inserted, "tasks", task.id, "parentID creates a cycle")
                    cursor = taskByID[pid]?.parentID
                }
            }
            if let pid = task.parentID { try require(taskByID[pid] != nil, "tasks", task.id, "parentID \(pid.uuidString) does not exist or is deleted") }
        }
        if v.newlyArchivedTaskIDs.isEmpty == false {
            let activeWork = try context.taskIDsWithActiveWork()
            let byParent = Dictionary(grouping: tasks, by: \.parentID)
            for id in v.newlyArchivedTaskIDs where taskByID[id]?.isArchivedForLifecycle == true {
                let branch = TaskTreeService.withDescendants([id], childrenByParentID: byParent)
                try require(activeWork.isDisjoint(with: branch), "tasks", id, "stop active timers or focus runs before archiving")
            }
        }
        for id in v.unarchivedTaskIDs where taskByID[id]?.isArchivedForLifecycle == false {
            var visited: Set<UUID> = [id], cursor = taskByID[id]?.parentID
            while let pid = cursor, visited.insert(pid).inserted {
                try require(taskByID[pid]?.isArchivedForLifecycle != true, "tasks", id, "restore archived ancestor \(pid.uuidString) first")
                cursor = taskByID[pid]?.parentID
            }
        }

        // Categories & assignments
        for cat in categories where (v.upsertedIDs["taskCategories"] ?? []).contains(cat.id) {
            let fields = v.upsertedFields["taskCategories"]?[cat.id] ?? []
            try require(!UserText.singleLine(cat.title).isEmpty, "taskCategories", cat.id, "title must not be empty")
            try require(cat.sortOrder.isFinite, "taskCategories", cat.id, "sortOrder must be finite")
            try checkVisual(color: fields.contains("colorHex") ? cat.colorHex : nil, icon: fields.contains("iconName") ? cat.iconName : nil, table: "taskCategories", id: cat.id)
        }
        let checkAssignFK = v.deletedTables.contains("tasks") || v.deletedTables.contains("taskCategories")
        for row in assignments where (v.upsertedIDs["taskCategoryAssignments"] ?? []).contains(row.id) || touchedTasks.contains(row.taskID) || checkAssignFK {
            guard let task = taskByID[row.taskID] else { throw refuse("taskCategoryAssignments", row.id, "taskID \(row.taskID.uuidString) does not exist or is deleted") }
            try require(categoryByID[row.categoryID] != nil, "taskCategoryAssignments", row.id, "categoryID \(row.categoryID.uuidString) does not exist or is deleted")
            try require(task.parentID == nil, "taskCategoryAssignments", row.id, "only root tasks can have a category assignment")
        }

        // Sessions, segments, Pomodoro runs
        let touchedSessions = (v.upsertedIDs["sessions"] ?? []).union(v.affectedSessionIDs)
        for s in sessions where touchedSessions.contains(s.id) || v.deletedTables.contains("tasks") {
            try require(taskByID[s.taskID] != nil, "sessions", s.id, "taskID \(s.taskID.uuidString) does not exist or is deleted")
            if touchedSessions.contains(s.id) {
                try require(TimeSessionSource(rawValue: s.sourceRaw) != nil, "sessions", s.id, "unknown source \"\(s.sourceRaw)\"")
                try checkTrackedTime("sessions", s.id, startedAt: s.startedAt, endedAt: s.endedAt, now: v.now)
            }
        }
        let touchedSegments = v.upsertedIDs["segments"] ?? []
        let checkSegFK = v.deletedTables.contains("tasks") || v.deletedTables.contains("sessions")
        for seg in segments where touchedSegments.contains(seg.id) || touchedSessions.contains(seg.sessionID) || checkSegFK {
            guard let session = sessionByID[seg.sessionID] else { throw refuse("segments", seg.id, "sessionID \(seg.sessionID.uuidString) does not exist or is deleted") }
            try require(taskByID[seg.taskID] != nil, "segments", seg.id, "taskID \(seg.taskID.uuidString) does not exist or is deleted")
            try require(seg.taskID == session.taskID, "segments", seg.id, "taskID does not match session \(session.id.uuidString)")
            if touchedSegments.contains(seg.id) {
                try require(TimeSessionSource(rawValue: seg.sourceRaw) != nil, "segments", seg.id, "unknown source \"\(seg.sourceRaw)\"")
                try checkTrackedTime("segments", seg.id, startedAt: seg.startedAt, endedAt: seg.endedAt, now: v.now)
            }
        }
        let touchedRuns = v.upsertedIDs["pomodoroRuns"] ?? []
        for run in pomodoroRuns where touchedRuns.contains(run.id) || checkSegFK {
            try require(taskByID[run.taskID] != nil, "pomodoroRuns", run.id, "taskID \(run.taskID.uuidString) does not exist or is deleted")
            if let sid = run.sessionID {
                guard let session = sessionByID[sid] else { throw refuse("pomodoroRuns", run.id, "sessionID \(sid.uuidString) does not exist or is deleted") }
                if touchedRuns.contains(run.id) { try require(session.taskID == run.taskID, "pomodoroRuns", run.id, "taskID does not match session \(sid.uuidString)") }
            }
            if touchedRuns.contains(run.id) {
                try require(PomodoroState(rawValue: run.stateRaw) != nil, "pomodoroRuns", run.id, "unknown state \"\(run.stateRaw)\"")
                try require(run.focusSecondsPlanned >= 1 && run.breakSecondsPlanned >= 1, "pomodoroRuns", run.id, "planned durations must be >= 1")
                if let lb = run.longBreakSecondsPlanned { try require(lb >= 1, "pomodoroRuns", run.id, "longBreakSecondsPlanned must be >= 1") }
                try require(PomodoroPlan.roundRange.contains(run.targetRounds), "pomodoroRuns", run.id, "targetRounds must be in \(PomodoroPlan.roundRange)")
                try require((0 ... run.targetRounds).contains(run.completedFocusRounds), "pomodoroRuns", run.id, "completedFocusRounds must be in 0...\(run.targetRounds)")
                if let start = run.startedAt { try checkTrackedTime("pomodoroRuns", run.id, startedAt: start, endedAt: run.endedAt, now: v.now) }
                else { try require(run.endedAt == nil, "pomodoroRuns", run.id, "endedAt requires startedAt") }
            }
        }

        // Countdowns, Inbox, Checklists & Visuals
        for ev in countdowns where (v.upsertedIDs["countdownEvents"] ?? []).contains(ev.id) {
            try require(!UserText.singleLine(ev.title).isEmpty, "countdownEvents", ev.id, "title must not be empty")
        }
        for item in inboxItems where (v.upsertedIDs["inboxItems"] ?? []).contains(item.id) {
            try require(!UserText.singleLine(item.title).isEmpty, "inboxItems", item.id, "title must not be empty")
            try require(item.sortOrder.isFinite, "inboxItems", item.id, "sortOrder must be finite")
        }
        let touchedItems = v.upsertedIDs["checklistItems"] ?? []
        for item in checklistItems where touchedItems.contains(item.id) || v.deletedTables.contains("tasks") {
            try require(taskByID[item.taskID] != nil, "checklistItems", item.id, "taskID \(item.taskID.uuidString) does not exist or is deleted")
            if touchedItems.contains(item.id) {
                try require(!UserText.singleLine(item.title).isEmpty, "checklistItems", item.id, "title must not be empty")
                try require(item.sortOrder.isFinite, "checklistItems", item.id, "sortOrder must be finite")
            }
        }
        let touchedVisuals = v.upsertedIDs["checklistItemVisuals"] ?? []
        for vis in checklistVisuals where touchedVisuals.contains(vis.id) || v.deletedTables.contains("checklistItems") {
            let fields = v.upsertedFields["checklistItemVisuals"]?[vis.id] ?? []
            try require(checklistByID[vis.checklistItemID] != nil, "checklistItemVisuals", vis.id, "checklistItemID \(vis.checklistItemID.uuidString) does not exist or is deleted")
            try checkVisual(color: fields.contains("colorHex") ? vis.colorHex : nil, icon: fields.contains("iconName") ? vis.iconName : nil, table: "checklistItemVisuals", id: vis.id)
        }

        // Preferences
        for pref in allPreferences where (v.upsertedIDs["syncedPreferences"] ?? []).contains(pref.id) {
            try validatePreference(pref, taskByID: taskByID)
        }

        // Recurrence & Quantity
        let generatedIDs = Set(recurrenceOccurrences.map(\.generatedTaskID))
        let touchedRules = v.upsertedIDs["taskRecurrenceRules"] ?? []
        for rule in recurrenceRules where touchedRules.contains(rule.id) || v.deletedTables.contains("tasks") {
            try require(taskByID[rule.templateTaskID] != nil, "taskRecurrenceRules", rule.id, "templateTaskID \(rule.templateTaskID.uuidString) does not exist or is deleted")
            if touchedRules.contains(rule.id) {
                try require(TaskRecurrenceCadence(rawValue: rule.cadenceRaw) != nil, "taskRecurrenceRules", rule.id, "unknown cadence \"\(rule.cadenceRaw)\"")
                try require(TaskRecurrenceDayKey.isCanonical(rule.startDayKey), "taskRecurrenceRules", rule.id, "startDayKey must be YYYY-MM-DD")
                try require(TimeZone(identifier: rule.timeZoneIdentifier) != nil, "taskRecurrenceRules", rule.id, "unknown timeZoneIdentifier \"\(rule.timeZoneIdentifier)\"")
                try require(!generatedIDs.contains(rule.templateTaskID), "taskRecurrenceRules", rule.id, "generated daily occurrence cannot have a recurrence rule")
            }
        }
        let touchedOccs = v.upsertedIDs["taskRecurrenceOccurrences"] ?? []
        let checkOccFK = v.deletedTables.contains("tasks") || v.deletedTables.contains("taskRecurrenceRules")
        for occ in recurrenceOccurrences where touchedOccs.contains(occ.id) || checkOccFK {
            guard let rule = ruleByID[occ.ruleID] else { throw refuse("taskRecurrenceOccurrences", occ.id, "ruleID \(occ.ruleID.uuidString) does not exist or is deleted") }
            try require(taskByID[occ.templateTaskID] != nil, "taskRecurrenceOccurrences", occ.id, "templateTaskID \(occ.templateTaskID.uuidString) does not exist or is deleted")
            try require(taskByID[occ.generatedTaskID] != nil, "taskRecurrenceOccurrences", occ.id, "generatedTaskID \(occ.generatedTaskID.uuidString) does not exist or is deleted")
            if touchedOccs.contains(occ.id) {
                try require(rule.templateTaskID == occ.templateTaskID, "taskRecurrenceOccurrences", occ.id, "templateTaskID does not match rule")
                try require(TaskRecurrenceDayKey.isCanonical(occ.occurrenceDayKey), "taskRecurrenceOccurrences", occ.id, "occurrenceDayKey must be YYYY-MM-DD")
                try require(TimeZone(identifier: occ.timeZoneIdentifier) != nil, "taskRecurrenceOccurrences", occ.id, "unknown timeZoneIdentifier \"\(occ.timeZoneIdentifier)\"")
            }
        }
        let touchedGoals = v.upsertedIDs["taskQuantityGoals"] ?? []
        for goal in quantityGoals where touchedGoals.contains(goal.id) || v.deletedTables.contains("tasks") {
            try require(taskByID[goal.taskID] != nil, "taskQuantityGoals", goal.id, "taskID \(goal.taskID.uuidString) does not exist or is deleted")
            if touchedGoals.contains(goal.id) {
                try require(TaskQuantityPolicy.valueRange.contains(goal.targetAmount), "taskQuantityGoals", goal.id, "targetAmount must be in \(TaskQuantityPolicy.valueRange)")
                try require(!UserText.singleLine(goal.unitLabel).isEmpty, "taskQuantityGoals", goal.id, "unitLabel must not be empty")
            }
        }
        let touchedEntries = v.upsertedIDs["taskQuantityEntries"] ?? []
        let checkEntryFK = v.deletedTables.contains("tasks") || v.deletedTables.contains("taskQuantityGoals")
        for entry in quantityEntries where touchedEntries.contains(entry.id) || checkEntryFK {
            try require(taskByID[entry.taskID] != nil, "taskQuantityEntries", entry.id, "taskID \(entry.taskID.uuidString) does not exist or is deleted")
            guard let goal = goalByID[entry.quantityGoalID] else { throw refuse("taskQuantityEntries", entry.id, "quantityGoalID \(entry.quantityGoalID.uuidString) does not exist or is deleted") }
            try require(goal.taskID == entry.taskID, "taskQuantityEntries", entry.id, "taskID does not match quantity goal")
            if touchedEntries.contains(entry.id) {
                try require(TaskQuantityPolicy.valueRange.contains(entry.amount), "taskQuantityEntries", entry.id, "amount must be in \(TaskQuantityPolicy.valueRange)")
            }
        }

        // Page lines
        let touchedPageLines = v.upsertedIDs["pageLines"] ?? []
        for line in pageLines where touchedPageLines.contains(line.id) || v.deletedTables.contains("tasks") {
            if let tid = line.taskID {
                try require(taskByID[tid] != nil, "pageLines", line.id, "taskID \(tid.uuidString) does not exist or is deleted")
            }
            if touchedPageLines.contains(line.id) {
                try require(TaskRecurrenceDayKey.isCanonical(line.dayKey), "pageLines", line.id, "dayKey must be YYYY-MM-DD")
                try require(PageLineKind(rawValue: line.kindRaw) != nil, "pageLines", line.id, "unknown kind \"\(line.kindRaw)\"")
                try require(line.sortOrder.isFinite, "pageLines", line.id, "sortOrder must be finite")
                if let minutes = line.minutes {
                    try require((1 ... TaskEstimatePolicy.minuteRange.upperBound).contains(minutes), "pageLines", line.id, "minutes must be in 1...\(TaskEstimatePolicy.minuteRange.upperBound)")
                }
            }
        }
    }

    // MARK: - Helpers

    private static func checkUnique<M: PersistentUUIDModel>(
        _ table: String, _ rows: [M], _ keyName: String, _ v: Context, by key: (M) -> String
    ) throws {
        guard let touched = v.upsertedIDs[table], touched.isEmpty == false else { return }
        for (logicalKey, group) in Dictionary(grouping: rows, by: key) where group.count > 1 {
            if let hit = group.first(where: { touched.contains($0.id) }) {
                throw refuse(table, hit.id, "duplicate \(keyName) \"\(logicalKey)\"")
            }
        }
    }

    private static func checkVisual(color: String?, icon: String?, table: String, id: UUID) throws {
        if let color { try require(TaskColorPalette.normalizedHex(color) != nil, table, id, "colorHex \"\(color)\" is not a valid 6-digit hex color") }
        if let icon { try require(SymbolCatalog.symbolNameSet.contains(icon), table, id, "iconName \"\(icon)\" is not a known SF Symbol") }
    }

    private static func checkTrackedTime(_ table: String, _ id: UUID, startedAt: Date, endedAt: Date?, now: Date) throws {
        switch TrackedTimePolicy.validateWrite(startedAt: startedAt, endedAt: endedAt, now: now) {
        case .valid: break
        case .invalidRange: throw refuse(table, id, "endedAt must be after startedAt")
        case .futureTime: throw refuse(table, id, "time cannot be in the future")
        }
    }

    private static func validatePreference(_ pref: SyncedPreference, taskByID: [UUID: TaskNode]) throws {
        guard let key = AppPreferenceKey(rawValue: pref.key) else {
            throw refuse("syncedPreferences", pref.id, "unknown preference key \"\(pref.key)\"")
        }
        let data = Data(pref.valueJSON.utf8)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw refuse("syncedPreferences", pref.id, "value is not valid JSON")
        }
        switch key {
        case .allowParallelTimers:
            try require(value.boolValue != nil, "syncedPreferences", pref.id, "\(key.rawValue) requires a boolean")
        case .todayHeatmapPeriod:
            try require(value.stringValue.flatMap(ActivityHeatmapPeriod.init(rawValue:)) != nil, "syncedPreferences", pref.id, "invalid \(key.rawValue)")
        case .quickStartTaskIDs, .todayHeatmapTaskIDs:
            let limit = key == .quickStartTaskIDs ? AppPreferenceValueSanitizer.maximumQuickStartTaskCount : AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount
            guard let array = value.arrayValue else { throw refuse("syncedPreferences", pref.id, "\(key.rawValue) requires an array of task UUIDs") }
            try require(array.count <= limit, "syncedPreferences", pref.id, "\(key.rawValue) accepts at most \(limit) IDs")
            for el in array {
                guard let id = el.stringValue.flatMap(UUID.init(uuidString:)) else { throw refuse("syncedPreferences", pref.id, "\(key.rawValue) contains invalid UUID") }
                try require(taskByID[id] != nil, "syncedPreferences", pref.id, "\(key.rawValue) references missing or deleted task \(id.uuidString)")
            }
        case .pomodoroPlans:
            guard let array = value.arrayValue else { throw refuse("syncedPreferences", pref.id, "PomodoroPlans requires an array") }
            try require(array.count <= AppPreferenceValueSanitizer.maximumPomodoroPlanCount, "syncedPreferences", pref.id, "PomodoroPlans accepts at most \(AppPreferenceValueSanitizer.maximumPomodoroPlanCount) plans")
            try require((try? JSONDecoder().decode([PomodoroPlan].self, from: data)) != nil, "syncedPreferences", pref.id, "PomodoroPlans could not be decoded")
            for item in array {
                guard case let .object(obj) = item else { throw refuse("syncedPreferences", pref.id, "each PomodoroPlan must be an object") }
                for f in ["focusMinutes", "shortBreakMinutes", "longBreakMinutes"] {
                    if let raw = obj[f] { try require(raw.intValue.map((5 ... 60).contains) == true, "syncedPreferences", pref.id, "PomodoroPlan.\(f) must be in 5...60") }
                }
                if let raw = obj["rounds"] { try require(raw.intValue.map(PomodoroPlan.roundRange.contains) == true, "syncedPreferences", pref.id, "PomodoroPlan.rounds must be in \(PomodoroPlan.roundRange)") }
            }
        }
    }

    private static func require(_ ok: Bool, _ table: String, _ id: UUID, _ reason: String) throws {
        if !ok { throw refuse(table, id, reason) }
    }

    private static func refuse(_ table: String, _ id: UUID, _ reason: String) -> CommandLineError {
        CommandLineError(code: .refused, message: "\(table) (\(id.uuidString)): \(reason).")
    }
}
