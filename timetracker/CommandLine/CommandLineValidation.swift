import Foundation

/// What a field may hold, and which rows fit together. The rules for acting on
/// tasks, time and lines are in the app's commands. Only what the script
/// changed is looked at: rows that iCloud has not completed yet are left alone.
@MainActor
enum CommandLineValidation {
    static func validate(
        fields: [String: [UUID: Set<String>]], before: [String: [UUID: [String: JSONValue]]], reader: DatabaseReader
    ) throws {
        var liveIDsByTable: [String: Set<UUID>] = [:]
        func liveIDs(_ name: String) throws -> Set<UUID> {
            if let ids = liveIDsByTable[name] { return ids }
            let ids = try DatabaseSchema.tables.first { $0.name == name }?.liveIDs(reader: reader) ?? []
            liveIDsByTable[name] = ids
            return ids
        }
        for table in DatabaseSchema.tables {
            guard let changed = fields[table.name], !changed.isEmpty else { continue }
            try table.checkReferences(upsertedIDs: Set(changed.keys), upsertedFields: changed, liveIDsFor: liveIDs, reader: reader)
            if table.hasLogicalKey { try table.checkUnique(touchedIDs: Set(changed.keys), reader: reader) }
        }
        // The changed rows that are still there.
        func each<Model>(_ table: DatabaseTable<Model>, _ check: (Model, Set<String>, (Bool, String) throws -> Void) throws -> Void) throws {
            guard let changed = fields[table.name], !changed.isEmpty else { return }
            for row in try table.fetchWinners(reader: reader) where row.deletedAt == nil {
                guard let names = changed[row.id] else { continue }
                try check(row, names) { if !$0 { throw refuse(table.name, row.id, $1) } }
            }
        }

        try each(DatabaseSchema.tasksTable) { task, _, require in
            try require(task.estimatedSeconds.map((1 ... TaskEstimatePolicy.maximumSeconds).contains) ?? true, "estimatedSeconds must be in 1...\(TaskEstimatePolicy.maximumSeconds)")
            try require(task.startDayKey.map(TaskRecurrenceDayKey.isCanonical) ?? true, "startDayKey must be YYYY-MM-DD")
        }
        let roots = try fields["taskCategoryAssignments"] == nil ? [] : DatabaseSchema.tasksTable.fetchWinners(reader: reader).filter { $0.parentID == nil }.map(\.id)
        let rootIDs = Set(roots)
        try each(DatabaseSchema.taskCategoryAssignmentsTable) { try $2(rootIDs.contains($0.taskID), "only root tasks can have a category assignment") }
        try each(DatabaseSchema.sessionsTable) { try $2(TimeSessionSource(rawValue: $0.sourceRaw) != nil, unknown("source", $0.sourceRaw, TimeSessionSource.self)) }
        try each(DatabaseSchema.segmentsTable) { try $2(TimeSessionSource(rawValue: $0.sourceRaw) != nil, unknown("source", $0.sourceRaw, TimeSessionSource.self)) }
        // A row with a key that the app does not know is not in the table.
        for row in try fields["syncedPreferences"].map({ changed in try reader.rows(SyncedPreference.self).filter { changed[$0.id] != nil && $0.deletedAt == nil } }) ?? [] {
            try validatePreference(row, preValue: before["syncedPreferences"]?[row.id]?["value"], liveTaskIDs: liveIDs("tasks"))
        }
        let ruleByID = try fields["taskRecurrenceOccurrences"] == nil ? [:] : DatabaseSchema.taskRecurrenceRulesTable.fetchWinners(reader: reader).latestByID()
        try each(DatabaseSchema.taskRecurrenceOccurrencesTable) { day, _, require in
            try require(
                day.generatedTaskID == TaskProgressIdentity.generatedTaskID(ruleID: day.ruleID, dayKey: day.occurrenceDayKey),
                "generatedTaskID is not the task of this day. The app makes the days: edit the rule, or addHistory() on the day"
            )
            try require(ruleByID[day.ruleID].map { $0.templateTaskID == day.templateTaskID } ?? true, "templateTaskID does not match rule")
            try require(TaskRecurrenceDayKey.isCanonical(day.occurrenceDayKey), "occurrenceDayKey must be YYYY-MM-DD")
            try require(TimeZone(identifier: day.timeZoneIdentifier) != nil, "unknown timeZoneIdentifier \"\(day.timeZoneIdentifier)\"")
        }
        let counted = try fields["taskQuantityGoals"] == nil ? [] : DatabaseSchema.taskQuantityEntriesTable.fetchWinners(reader: reader)
            .filter { $0.deletedAt == nil && before["taskQuantityEntries"]?[$0.id] != nil }.map(\.quantityGoalID)
        let countedIDs = Set(counted)
        try each(DatabaseSchema.taskQuantityGoalsTable) { goal, names, require in
            try require(TaskQuantityPolicy.valueRange.contains(goal.targetAmount), "targetAmount must be in \(TaskQuantityPolicy.valueRange)")
            guard names.contains("unitLabel"), let oldUnit = before["taskQuantityGoals"]?[goal.id]?["unitLabel"]?.stringValue else { return }
            try require(!TaskDraftProgressMutationService.unitChangeWouldReinterpretProgress(
                oldUnitLabel: oldUnit, newUnitLabel: goal.unitLabel, hasActiveEntries: countedIDs.contains(goal.id)
            ), "unitLabel cannot change while the goal has amounts. Delete its taskQuantityEntries, or set goal to null and to the new one in one script")
        }
    }

    /// Text as the app's fields store it.
    static func normalized(_ fields: [String: JSONValue], in table: any AnyDatabaseTable, id: UUID) throws -> [String: JSONValue] {
        var result = fields
        if table.name == "pageLines" {
            try require(result["dayKey"] != .null, table.name, id, "dayKey is a day (YYYY-MM-DD). A line goes to a project with projectID alone, so leave it out")
        }
        // Each task is pinned once.
        if table.name == "syncedPreferences", let items = result["value"]?.arrayValue, items.allSatisfy({ $0.uuid != nil }) {
            result["value"] = .array(items.enumerated().filter { items.firstIndex(of: $0.element) == $0.offset }.map(\.element))
        }
        if table.name == "pageLines", let raw = result["text"]?.stringValue { result["text"] = .string(UserText.singleLine(raw)) }
        if let field = table.name == "taskQuantityGoals" ? "unitLabel" : table.titleField, let raw = result[field]?.stringValue {
            let clean = UserText.singleLine(raw)
            try require(!clean.isEmpty, table.name, id, "\(field) must not be empty")
            result[field] = .string(clean)
        }
        for field in ["notes", "note"] {
            if let raw = result[field]?.stringValue { result[field] = UserText.note(raw).map(JSONValue.string) ?? .null }
        }
        if let hex = result["colorHex"]?.stringValue { try require(TaskColorPalette.normalizedHex(hex) != nil, table.name, id, "colorHex \"\(hex)\" is not a valid 6-digit hex color") }
        if let icon = result["iconName"]?.stringValue { try require(SymbolCatalog.symbolNameSet.contains(icon), table.name, id, "iconName \"\(icon)\" is not a known SF Symbol") }
        return result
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

    static func unknown<Value: CaseIterable & RawRepresentable<String>>(_ field: String, _ raw: String, _: Value.Type) -> String {
        "unknown \(field) \"\(raw)\"; use \(Value.allCases.map(\.rawValue).joined(separator: ", "))."
    }

    private static func require(_ ok: Bool, _ table: String, _ id: UUID, _ reason: String) throws {
        if !ok { throw refuse(table, id, reason) }
    }

    private static func refuse(_ table: String, _ id: UUID, _ reason: String) -> CommandLineError {
        CommandLineError(code: .refused, message: "\(table) (\(id.uuidString)): \(reason)\(reason.hasSuffix(".") ? "" : ".")")
    }
}
