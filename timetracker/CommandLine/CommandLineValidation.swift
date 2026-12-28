import Foundation
import SwiftData

/// Post-mutation validation for `CommandLineService`, run inside the same
/// transaction right before `save()` so any violation rolls back the entire batch.
/// Only rows written by this commit and rows referencing IDs deleted in this
/// commit are checked; pre-existing iCloud orphans or duplicates are ignored.
@MainActor
enum CommandLineValidation {
    struct Context {
        let upsertedIDs: [String: Set<UUID>]
        let upsertedFields: [String: [UUID: Set<String>]]
        let deletedIDs: [String: Set<UUID>]
        let preArchivedTaskIDs: Set<UUID>
        let affectedSessionIDs: Set<UUID>
        let now: Date
    }

    static func validate(_ v: Context, in context: ModelContext) throws {
        func live<M>(_ t: DatabaseTable<M>, deduplicated: Bool = false) throws -> [M] {
            try (deduplicated ? t.fetchDeduplicated(context: context) : t.fetchWinners(context: context)).filter { $0.deletedAt == nil }
        }
        func touched(_ table: String) -> Set<UUID> { v.upsertedIDs[table] ?? [] }
        func deleted(_ table: String) -> Set<UUID> { v.deletedIDs[table] ?? [] }

        let deletedTasks = deleted("tasks")
        let deletedCategories = deleted("taskCategories")
        let deletedSessions = deleted("sessions")
        let deletedChecklistItems = deleted("checklistItems")
        let deletedRules = deleted("taskRecurrenceRules")
        let deletedGoals = deleted("taskQuantityGoals")

        let tasks = try live(DatabaseSchema.tasksTable)
        let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

        // Tasks
        let touchedTasks = touched("tasks")
        for task in tasks {
            if touchedTasks.contains(task.id) {
                let fields = v.upsertedFields["tasks"]?[task.id] ?? []
                try require(!UserText.singleLine(task.title).isEmpty, "tasks", task.id, "title must not be empty")
                try require(task.sortOrder.isFinite, "tasks", task.id, "sortOrder must be finite")
                if let sec = task.estimatedSeconds {
                    try require((1 ... TaskEstimatePolicy.maximumSeconds).contains(sec), "tasks", task.id, "estimatedSeconds must be in 1...\(TaskEstimatePolicy.maximumSeconds)")
                }
                try checkVisual(color: fields.contains("colorHex") ? task.colorHex : nil, icon: fields.contains("iconName") ? task.iconName : nil, table: "tasks", id: task.id)
                if let pid = task.parentID {
                    try require(taskByID[pid] != nil, "tasks", task.id, "parentID \(pid.uuidString) does not exist or is deleted")
                }
                var visited: Set<UUID> = [task.id], cursor = task.parentID
                while let pid = cursor {
                    try require(visited.insert(pid).inserted, "tasks", task.id, "parentID creates a cycle")
                    cursor = taskByID[pid]?.parentID
                }
            } else if let pid = task.parentID, deletedTasks.contains(pid) {
                throw refuse("tasks", task.id, "parentID \(pid.uuidString) was deleted")
            }
        }
        let newlyArchived = touchedTasks.filter { !v.preArchivedTaskIDs.contains($0) && taskByID[$0]?.isArchivedForLifecycle == true }
        if !newlyArchived.isEmpty {
            let activeWork = try context.taskIDsWithActiveWork()
            let byParent = Dictionary(grouping: tasks, by: \.parentID)
            for id in newlyArchived {
                let branch = TaskTreeService.withDescendants([id], childrenByParentID: byParent)
                try require(activeWork.isDisjoint(with: branch), "tasks", id, "stop active timers or focus runs before archiving")
            }
        }
        for id in touchedTasks where v.preArchivedTaskIDs.contains(id) && taskByID[id]?.isArchivedForLifecycle == false {
            var visited: Set<UUID> = [id], cursor = taskByID[id]?.parentID
            while let pid = cursor, visited.insert(pid).inserted {
                try require(taskByID[pid]?.isArchivedForLifecycle != true, "tasks", id, "restore archived ancestor \(pid.uuidString) first")
                cursor = taskByID[pid]?.parentID
            }
        }

        // Categories & assignments
        let touchedCats = touched("taskCategories")
        let touchedAssigns = touched("taskCategoryAssignments")
        if !touchedCats.isEmpty || !touchedAssigns.isEmpty || !touchedTasks.isEmpty || !deletedTasks.isEmpty || !deletedCategories.isEmpty {
            let categories = try live(DatabaseSchema.taskCategoriesTable)
            let categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
            for cat in categories where touchedCats.contains(cat.id) {
                let fields = v.upsertedFields["taskCategories"]?[cat.id] ?? []
                try require(!UserText.singleLine(cat.title).isEmpty, "taskCategories", cat.id, "title must not be empty")
                try require(cat.sortOrder.isFinite, "taskCategories", cat.id, "sortOrder must be finite")
                try checkVisual(color: fields.contains("colorHex") ? cat.colorHex : nil, icon: fields.contains("iconName") ? cat.iconName : nil, table: "taskCategories", id: cat.id)
            }
            if !touchedAssigns.isEmpty || !touchedTasks.isEmpty || !deletedTasks.isEmpty || !deletedCategories.isEmpty {
                let assignments = try live(DatabaseSchema.taskCategoryAssignmentsTable, deduplicated: true)
                try checkUnique("taskCategoryAssignments", assignments, "taskID", touchedAssigns) { $0.taskID.uuidString }
                for row in assignments {
                    if touchedAssigns.contains(row.id) {
                        guard let task = taskByID[row.taskID] else { throw refuse("taskCategoryAssignments", row.id, "taskID \(row.taskID.uuidString) does not exist or is deleted") }
                        try require(categoryByID[row.categoryID] != nil, "taskCategoryAssignments", row.id, "categoryID \(row.categoryID.uuidString) does not exist or is deleted")
                        try require(task.parentID == nil, "taskCategoryAssignments", row.id, "only root tasks can have a category assignment")
                    } else if deletedTasks.contains(row.taskID) {
                        throw refuse("taskCategoryAssignments", row.id, "taskID \(row.taskID.uuidString) was deleted")
                    } else if deletedCategories.contains(row.categoryID) {
                        throw refuse("taskCategoryAssignments", row.id, "categoryID \(row.categoryID.uuidString) was deleted")
                    } else if touchedTasks.contains(row.taskID), let task = taskByID[row.taskID] {
                        try require(task.parentID == nil, "taskCategoryAssignments", row.id, "only root tasks can have a category assignment")
                    }
                }
            }
        }

        // Sessions, segments, Pomodoro runs
        let touchedSessions = touched("sessions").union(v.affectedSessionIDs)
        let touchedSegments = touched("segments")
        let touchedRuns = touched("pomodoroRuns")
        if !touchedSessions.isEmpty || !touchedSegments.isEmpty || !touchedRuns.isEmpty || !deletedTasks.isEmpty || !deletedSessions.isEmpty {
            let sessions = try live(DatabaseSchema.sessionsTable)
            let sessionByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
            for s in sessions {
                if touchedSessions.contains(s.id) {
                    if touched("sessions").contains(s.id) || deletedTasks.contains(s.taskID) {
                        try require(taskByID[s.taskID] != nil, "sessions", s.id, "taskID \(s.taskID.uuidString) does not exist or is deleted")
                    }
                    try require(TimeSessionSource(rawValue: s.sourceRaw) != nil, "sessions", s.id, "unknown source \"\(s.sourceRaw)\"")
                    try checkTrackedTime("sessions", s.id, startedAt: s.startedAt, endedAt: s.endedAt, now: v.now)
                } else if deletedTasks.contains(s.taskID) {
                    throw refuse("sessions", s.id, "taskID \(s.taskID.uuidString) was deleted")
                }
            }
            if !touchedSegments.isEmpty || !touchedSessions.isEmpty || !deletedTasks.isEmpty || !deletedSessions.isEmpty {
                for seg in try live(DatabaseSchema.segmentsTable) {
                    if touchedSegments.contains(seg.id) {
                        guard let session = sessionByID[seg.sessionID] else { throw refuse("segments", seg.id, "sessionID \(seg.sessionID.uuidString) does not exist or is deleted") }
                        try require(taskByID[seg.taskID] != nil, "segments", seg.id, "taskID \(seg.taskID.uuidString) does not exist or is deleted")
                        try require(seg.taskID == session.taskID, "segments", seg.id, "taskID does not match session \(session.id.uuidString)")
                        try require(TimeSessionSource(rawValue: seg.sourceRaw) != nil, "segments", seg.id, "unknown source \"\(seg.sourceRaw)\"")
                        try checkTrackedTime("segments", seg.id, startedAt: seg.startedAt, endedAt: seg.endedAt, now: v.now)
                    } else if deletedSessions.contains(seg.sessionID) {
                        throw refuse("segments", seg.id, "sessionID \(seg.sessionID.uuidString) was deleted")
                    } else if deletedTasks.contains(seg.taskID) {
                        throw refuse("segments", seg.id, "taskID \(seg.taskID.uuidString) was deleted")
                    } else if touchedSessions.contains(seg.sessionID), let session = sessionByID[seg.sessionID] {
                        try require(seg.taskID == session.taskID, "segments", seg.id, "taskID does not match session \(session.id.uuidString)")
                    }
                }
            }
            if !touchedRuns.isEmpty || !deletedTasks.isEmpty || !deletedSessions.isEmpty {
                for run in try live(DatabaseSchema.pomodoroRunsTable) {
                    if touchedRuns.contains(run.id) {
                        try require(taskByID[run.taskID] != nil, "pomodoroRuns", run.id, "taskID \(run.taskID.uuidString) does not exist or is deleted")
                        if let sid = run.sessionID {
                            guard let session = sessionByID[sid] else { throw refuse("pomodoroRuns", run.id, "sessionID \(sid.uuidString) does not exist or is deleted") }
                            try require(session.taskID == run.taskID, "pomodoroRuns", run.id, "taskID does not match session \(sid.uuidString)")
                        }
                        try require(PomodoroState(rawValue: run.stateRaw) != nil, "pomodoroRuns", run.id, "unknown state \"\(run.stateRaw)\"")
                        try require(run.focusSecondsPlanned >= 1 && run.breakSecondsPlanned >= 1, "pomodoroRuns", run.id, "planned durations must be >= 1")
                        if let lb = run.longBreakSecondsPlanned { try require(lb >= 1, "pomodoroRuns", run.id, "longBreakSecondsPlanned must be >= 1") }
                        try require(PomodoroPlan.roundRange.contains(run.targetRounds), "pomodoroRuns", run.id, "targetRounds must be in \(PomodoroPlan.roundRange)")
                        try require((0 ... run.targetRounds).contains(run.completedFocusRounds), "pomodoroRuns", run.id, "completedFocusRounds must be in 0...\(run.targetRounds)")
                        if let start = run.startedAt { try checkTrackedTime("pomodoroRuns", run.id, startedAt: start, endedAt: run.endedAt, now: v.now) }
                        else { try require(run.endedAt == nil, "pomodoroRuns", run.id, "endedAt requires startedAt") }
                    } else if deletedTasks.contains(run.taskID) {
                        throw refuse("pomodoroRuns", run.id, "taskID \(run.taskID.uuidString) was deleted")
                    } else if let sid = run.sessionID, deletedSessions.contains(sid) {
                        throw refuse("pomodoroRuns", run.id, "sessionID \(sid.uuidString) was deleted")
                    }
                }
            }
        }

        // Countdowns & Inbox
        let touchedCountdowns = touched("countdownEvents")
        if !touchedCountdowns.isEmpty {
            for ev in try live(DatabaseSchema.countdownEventsTable) where touchedCountdowns.contains(ev.id) {
                try require(!UserText.singleLine(ev.title).isEmpty, "countdownEvents", ev.id, "title must not be empty")
            }
        }
        let touchedInbox = touched("inboxItems")
        if !touchedInbox.isEmpty {
            for item in try live(DatabaseSchema.inboxItemsTable) where touchedInbox.contains(item.id) {
                try require(!UserText.singleLine(item.title).isEmpty, "inboxItems", item.id, "title must not be empty")
                try require(item.sortOrder.isFinite, "inboxItems", item.id, "sortOrder must be finite")
            }
        }

        // Checklists & Visuals
        let touchedItems = touched("checklistItems"), touchedVisuals = touched("checklistItemVisuals")
        if !touchedItems.isEmpty || !touchedVisuals.isEmpty || !deletedTasks.isEmpty || !deletedChecklistItems.isEmpty {
            let items = try live(DatabaseSchema.checklistItemsTable)
            let checklistByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            for item in items {
                if touchedItems.contains(item.id) {
                    try require(taskByID[item.taskID] != nil, "checklistItems", item.id, "taskID \(item.taskID.uuidString) does not exist or is deleted")
                    try require(!UserText.singleLine(item.title).isEmpty, "checklistItems", item.id, "title must not be empty")
                    try require(item.sortOrder.isFinite, "checklistItems", item.id, "sortOrder must be finite")
                } else if deletedTasks.contains(item.taskID) {
                    throw refuse("checklistItems", item.id, "taskID \(item.taskID.uuidString) was deleted")
                }
            }
            if !touchedVisuals.isEmpty || !deletedChecklistItems.isEmpty {
                let visuals = try live(DatabaseSchema.checklistItemVisualsTable, deduplicated: true)
                try checkUnique("checklistItemVisuals", visuals, "checklistItemID", touchedVisuals) { $0.checklistItemID.uuidString }
                for vis in visuals {
                    if touchedVisuals.contains(vis.id) {
                        let fields = v.upsertedFields["checklistItemVisuals"]?[vis.id] ?? []
                        try require(checklistByID[vis.checklistItemID] != nil, "checklistItemVisuals", vis.id, "checklistItemID \(vis.checklistItemID.uuidString) does not exist or is deleted")
                        try checkVisual(color: fields.contains("colorHex") ? vis.colorHex : nil, icon: fields.contains("iconName") ? vis.iconName : nil, table: "checklistItemVisuals", id: vis.id)
                    } else if deletedChecklistItems.contains(vis.checklistItemID) {
                        throw refuse("checklistItemVisuals", vis.id, "checklistItemID \(vis.checklistItemID.uuidString) was deleted")
                    }
                }
            }
        }

        // Preferences
        let touchedPrefs = touched("syncedPreferences")
        if !touchedPrefs.isEmpty {
            let allPreferences = try context.fetch(FetchDescriptor<SyncedPreference>()).deduplicatedByID().filter { $0.deletedAt == nil }
            try checkUnique("syncedPreferences", allPreferences, "key", touchedPrefs) { $0.key }
            for pref in allPreferences where touchedPrefs.contains(pref.id) {
                try validatePreference(pref, taskByID: taskByID)
            }
        }

        // Recurrence
        let touchedRules = touched("taskRecurrenceRules"), touchedOccs = touched("taskRecurrenceOccurrences")
        if !touchedRules.isEmpty || !touchedOccs.isEmpty || !deletedTasks.isEmpty || !deletedRules.isEmpty {
            let rules = try live(DatabaseSchema.taskRecurrenceRulesTable, deduplicated: true)
            let occs = try live(DatabaseSchema.taskRecurrenceOccurrencesTable, deduplicated: true)
            let ruleByID = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
            let generatedIDs = Set(occs.map(\.generatedTaskID))
            try checkUnique("taskRecurrenceRules", rules, "templateTaskID", touchedRules) { $0.templateTaskID.uuidString }
            try checkUnique("taskRecurrenceOccurrences", occs, "ruleID+occurrenceDayKey", touchedOccs) { "\($0.ruleID.uuidString)|\($0.occurrenceDayKey)" }
            for rule in rules {
                if touchedRules.contains(rule.id) {
                    try require(taskByID[rule.templateTaskID] != nil, "taskRecurrenceRules", rule.id, "templateTaskID \(rule.templateTaskID.uuidString) does not exist or is deleted")
                    try require(TaskRecurrenceCadence(rawValue: rule.cadenceRaw) != nil, "taskRecurrenceRules", rule.id, "unknown cadence \"\(rule.cadenceRaw)\"")
                    try require(TaskRecurrenceDayKey.isCanonical(rule.startDayKey), "taskRecurrenceRules", rule.id, "startDayKey must be YYYY-MM-DD")
                    try require(TimeZone(identifier: rule.timeZoneIdentifier) != nil, "taskRecurrenceRules", rule.id, "unknown timeZoneIdentifier \"\(rule.timeZoneIdentifier)\"")
                    try require(!generatedIDs.contains(rule.templateTaskID), "taskRecurrenceRules", rule.id, "generated daily occurrence cannot have a recurrence rule")
                } else if deletedTasks.contains(rule.templateTaskID) {
                    throw refuse("taskRecurrenceRules", rule.id, "templateTaskID \(rule.templateTaskID.uuidString) was deleted")
                }
            }
            for occ in occs {
                if touchedOccs.contains(occ.id) {
                    guard let rule = ruleByID[occ.ruleID] else { throw refuse("taskRecurrenceOccurrences", occ.id, "ruleID \(occ.ruleID.uuidString) does not exist or is deleted") }
                    try require(taskByID[occ.templateTaskID] != nil, "taskRecurrenceOccurrences", occ.id, "templateTaskID \(occ.templateTaskID.uuidString) does not exist or is deleted")
                    try require(taskByID[occ.generatedTaskID] != nil, "taskRecurrenceOccurrences", occ.id, "generatedTaskID \(occ.generatedTaskID.uuidString) does not exist or is deleted")
                    try require(rule.templateTaskID == occ.templateTaskID, "taskRecurrenceOccurrences", occ.id, "templateTaskID does not match rule")
                    try require(TaskRecurrenceDayKey.isCanonical(occ.occurrenceDayKey), "taskRecurrenceOccurrences", occ.id, "occurrenceDayKey must be YYYY-MM-DD")
                    try require(TimeZone(identifier: occ.timeZoneIdentifier) != nil, "taskRecurrenceOccurrences", occ.id, "unknown timeZoneIdentifier \"\(occ.timeZoneIdentifier)\"")
                } else if deletedRules.contains(occ.ruleID) {
                    throw refuse("taskRecurrenceOccurrences", occ.id, "ruleID \(occ.ruleID.uuidString) was deleted")
                } else if deletedTasks.contains(occ.templateTaskID) || deletedTasks.contains(occ.generatedTaskID) {
                    throw refuse("taskRecurrenceOccurrences", occ.id, "referenced task was deleted")
                }
            }
        }

        // Quantity goals & entries
        let touchedGoals = touched("taskQuantityGoals"), touchedEntries = touched("taskQuantityEntries")
        if !touchedGoals.isEmpty || !touchedEntries.isEmpty || !deletedTasks.isEmpty || !deletedGoals.isEmpty {
            let goals = try live(DatabaseSchema.taskQuantityGoalsTable, deduplicated: true)
            let goalByID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
            try checkUnique("taskQuantityGoals", goals, "taskID", touchedGoals) { $0.taskID.uuidString }
            for goal in goals {
                if touchedGoals.contains(goal.id) {
                    try require(taskByID[goal.taskID] != nil, "taskQuantityGoals", goal.id, "taskID \(goal.taskID.uuidString) does not exist or is deleted")
                    try require(TaskQuantityPolicy.valueRange.contains(goal.targetAmount), "taskQuantityGoals", goal.id, "targetAmount must be in \(TaskQuantityPolicy.valueRange)")
                    try require(!UserText.singleLine(goal.unitLabel).isEmpty, "taskQuantityGoals", goal.id, "unitLabel must not be empty")
                } else if deletedTasks.contains(goal.taskID) {
                    throw refuse("taskQuantityGoals", goal.id, "taskID \(goal.taskID.uuidString) was deleted")
                }
            }
            if !touchedEntries.isEmpty || !deletedTasks.isEmpty || !deletedGoals.isEmpty {
                for entry in try live(DatabaseSchema.taskQuantityEntriesTable) {
                    if touchedEntries.contains(entry.id) {
                        try require(taskByID[entry.taskID] != nil, "taskQuantityEntries", entry.id, "taskID \(entry.taskID.uuidString) does not exist or is deleted")
                        guard let goal = goalByID[entry.quantityGoalID] else { throw refuse("taskQuantityEntries", entry.id, "quantityGoalID \(entry.quantityGoalID.uuidString) does not exist or is deleted") }
                        try require(goal.taskID == entry.taskID, "taskQuantityEntries", entry.id, "taskID does not match quantity goal")
                        try require(TaskQuantityPolicy.valueRange.contains(entry.amount), "taskQuantityEntries", entry.id, "amount must be in \(TaskQuantityPolicy.valueRange)")
                    } else if deletedTasks.contains(entry.taskID) {
                        throw refuse("taskQuantityEntries", entry.id, "taskID \(entry.taskID.uuidString) was deleted")
                    } else if deletedGoals.contains(entry.quantityGoalID) {
                        throw refuse("taskQuantityEntries", entry.id, "quantityGoalID \(entry.quantityGoalID.uuidString) was deleted")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private static func checkUnique<M: PersistentUUIDModel>(
        _ table: String, _ rows: [M], _ keyName: String, _ touched: Set<UUID>, by key: (M) -> String
    ) throws {
        guard !touched.isEmpty else { return }
        let touchedKeys = Set(rows.filter { touched.contains($0.id) }.map(key))
        for (logicalKey, group) in Dictionary(grouping: rows.filter { touchedKeys.contains(key($0)) }, by: key) where group.count > 1 {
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
        let value: JSONValue
        do { value = try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw refuse("syncedPreferences", pref.id, "value is not valid JSON") }
        switch key {
        case .allowParallelTimers, .showGrossAndWallTogether:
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
            do { _ = try JSONDecoder().decode([PomodoroPlan].self, from: data) }
            catch { throw refuse("syncedPreferences", pref.id, "PomodoroPlans could not be decoded") }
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
