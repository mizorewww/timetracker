import Foundation

/// Why a workspace change was refused. Callers read the case name and its IDs.
nonisolated enum TaskWorkspaceOverlayError: Error, Equatable, Sendable {
    case categoryUnavailable(UUID)
    case categoryAlreadyExists(UUID)
    case taskUnavailable(UUID)
    case checklistItemUnavailable(UUID)
    case taskArchived(UUID)
    case childTaskCannotHaveCategory
    case hierarchyCycle
    case depthExceeded
    case invalidEstimate(Int)
    case unknownIcon(String)
    /// The color is not in the palette.
    case unknownColor(String)
}

nonisolated enum TaskWorkspaceOperation: Equatable, Sendable {
    case createCategory(TaskWorkspaceCategory)
    case updateCategory(before: TaskWorkspaceCategory, after: TaskWorkspaceCategory)
    case createTask(TaskWorkspaceTask)
    case updateTask(before: TaskWorkspaceTask, after: TaskWorkspaceTask)
    case archiveTask(before: TaskWorkspaceTask, after: TaskWorkspaceTask, affectedDescendantIDs: [UUID])
    case restoreTask(before: TaskWorkspaceTask, after: TaskWorkspaceTask)
    case createChecklistItem(TaskWorkspaceChecklistItem)
    case updateChecklistItem(before: TaskWorkspaceChecklistItem, after: TaskWorkspaceChecklistItem)
}

/// Validates and stages workspace edits in memory before committing them
/// atomically.
nonisolated struct TaskWorkspaceOverlay: Sendable {
    /// Deepest ancestor chain a task may have; matches the number of path
    /// components the task tree displays.
    static let maximumAncestorDepth = TaskTreeService.maximumDisplayedPathComponents

    private(set) var snapshot: TaskWorkspaceSnapshot {
        didSet { index = Index(snapshot) }
    }

    private(set) var operations: [TaskWorkspaceOperation] = []
    private var index: Index

    init(snapshot: TaskWorkspaceSnapshot) {
        self.snapshot = snapshot
        index = Index(snapshot)
    }

    func category(id: UUID) -> TaskWorkspaceCategory? {
        index.categories[id]
    }

    func task(id: UUID) -> TaskWorkspaceTask? {
        index.tasks[id]
    }

    func checklistItem(id: UUID) -> TaskWorkspaceChecklistItem? {
        index.checklistItems[id]
    }

    // MARK: - Categories

    mutating func createCategory(
        id: UUID = UUID(),
        _ values: TaskWorkspaceCategory.Values
    ) throws -> TaskWorkspaceCategory {
        let values = try checked(values)
        try requireUnusedCategoryName(values.title)
        let category = TaskWorkspaceCategory(
            id: id,
            values: values,
            sortOrder: SortOrderPolicy.after(snapshot.categories.map(\.sortOrder).max())
        )
        replaceSnapshot(categories: snapshot.categories + [category])
        operations.append(.createCategory(category))
        return category
    }

    mutating func updateCategory(
        id: UUID,
        _ values: TaskWorkspaceCategory.Values
    ) throws -> TaskWorkspaceCategory {
        guard let before = category(id: id) else {
            throw TaskWorkspaceOverlayError.categoryUnavailable(id)
        }
        let values = try checked(values, replacing: before)
        if values.title != before.title {
            try requireUnusedCategoryName(values.title, except: id)
        }
        let after = TaskWorkspaceCategory(id: id, values: values, sortOrder: before.sortOrder)
        guard after != before else { return before }
        replaceSnapshot(categories: snapshot.categories.replacing(after))
        operations.append(.updateCategory(before: before, after: after))
        return after
    }

    // MARK: - Tasks

    mutating func createTask(
        id: UUID = UUID(),
        _ values: TaskWorkspaceTask.Values
    ) throws -> TaskWorkspaceTask {
        let siblings = snapshot.tasks.filter { $0.parentID == values.parentID }
        var task = try TaskWorkspaceTask(
            id: id,
            values: checked(values, for: id),
            sortOrder: SortOrderPolicy.after(siblings.map(\.sortOrder).max())
        )
        replaceSnapshot(tasks: snapshot.tasks + [task])
        task.path = index.tasks[id]?.path ?? task.path
        operations.append(.createTask(task))
        return task
    }

    mutating func updateTask(id: UUID, _ values: TaskWorkspaceTask.Values) throws -> TaskWorkspaceTask {
        let before = try availableTask(id)
        if before.dailyRecurrence != nil, values.dailyRecurrence == nil {
            throw TaskProgressDraftMutationError.existingRecurrenceMustBePreserved
        }
        if let rule = before.dailyRecurrence, let newRule = values.dailyRecurrence,
           rule.startDayKey != newRule.startDayKey || rule.timeZoneIdentifier != newRule.timeZoneIdentifier
        {
            throw TaskRecurrenceMutationError.immutableRuleConfiguration
        }
        if before.isDailyOccurrence, values.dailyRecurrence != nil {
            throw TaskRecurrenceMutationError.templateUnavailable
        }
        var after = try TaskWorkspaceTask(
            id: id,
            values: checked(values, for: id, replacing: before),
            sortOrder: before.sortOrder
        )
        if before.hasQuantityProgress, let goal = before.quantityGoal, let newGoal = after.quantityGoal,
           goal.unitLabel.trimmingCharacters(in: .whitespacesAndNewlines) != newGoal.unitLabel
        {
            throw TaskProgressDraftMutationError.unitChangeRequiresProgressReset
        }
        after.hasQuantityProgress = before.hasQuantityProgress
        after.isDailyOccurrence = before.isDailyOccurrence
        after.path = before.path
        guard after != before else { return before }
        replaceSnapshot(tasks: snapshot.tasks.replacing(after))
        after.path = index.tasks[id]?.path ?? after.path
        operations.append(.updateTask(before: before, after: after))
        return after
    }

    mutating func archiveTask(id: UUID) throws -> TaskWorkspaceTask {
        guard let before = task(id: id) else {
            throw TaskWorkspaceOverlayError.taskUnavailable(id)
        }
        guard before.isArchived == false else { return before }
        var after = before
        after.isArchived = true
        operations.append(.archiveTask(
            before: before,
            after: after,
            affectedDescendantIDs: subtreeLevels(of: id).dropFirst().joined().sorted()
        ))
        replaceSnapshot(tasks: snapshot.tasks.replacing(after))
        return after
    }

    /// Brings back an archived task whose ancestors are not archived.
    mutating func restoreTask(id: UUID) throws -> TaskWorkspaceTask {
        guard let before = task(id: id) else {
            throw TaskWorkspaceOverlayError.taskUnavailable(id)
        }
        guard before.isArchived else { return before }
        if let parentID = before.parentID { _ = try availableTask(parentID) }
        var after = before
        after.isArchived = false
        operations.append(.restoreTask(before: before, after: after))
        replaceSnapshot(tasks: snapshot.tasks.replacing(after))
        return after
    }

    // MARK: - Checklists

    mutating func createChecklistItem(
        id: UUID = UUID(),
        taskID: UUID,
        _ values: TaskWorkspaceChecklistItem.Values
    ) throws -> TaskWorkspaceChecklistItem {
        _ = try availableTask(taskID)
        let siblings = snapshot.checklistItems.filter { $0.taskID == taskID }
        let item = try TaskWorkspaceChecklistItem(
            id: id,
            taskID: taskID,
            values: checked(values),
            sortOrder: SortOrderPolicy.after(siblings.map(\.sortOrder).max())
        )
        replaceSnapshot(checklistItems: snapshot.checklistItems + [item])
        operations.append(.createChecklistItem(item))
        return item
    }

    mutating func updateChecklistItem(
        id: UUID,
        _ values: TaskWorkspaceChecklistItem.Values
    ) throws -> TaskWorkspaceChecklistItem {
        let before = try availableChecklistItem(id)
        let after = try TaskWorkspaceChecklistItem(
            id: id,
            taskID: before.taskID,
            values: checked(values, replacing: before),
            sortOrder: before.sortOrder
        )
        guard after != before else { return before }
        replaceSnapshot(checklistItems: snapshot.checklistItems.replacing(after))
        operations.append(.updateChecklistItem(before: before, after: after))
        return after
    }
}

// MARK: - Checks

private nonisolated extension TaskWorkspaceOverlay {
    /// Lookups, rebuilt once per change.
    struct Index {
        let categories: [UUID: TaskWorkspaceCategory]
        let tasks: [UUID: TaskWorkspaceTask]
        let checklistItems: [UUID: TaskWorkspaceChecklistItem]
        let childIDs: [UUID: [UUID]]

        init(_ snapshot: TaskWorkspaceSnapshot) {
            categories = snapshot.categories.reduce(into: [:]) { $0[$1.id] = $1 }
            tasks = snapshot.tasks.reduce(into: [:]) { $0[$1.id] = $1 }
            checklistItems = snapshot.checklistItems.reduce(into: [:]) { $0[$1.id] = $1 }
            childIDs = snapshot.tasks.reduce(into: [:]) { result, task in
                guard let parentID = task.parentID else { return }
                result[parentID, default: []].append(task.id)
            }
        }
    }

    func checked(
        _ values: TaskWorkspaceCategory.Values,
        replacing before: TaskWorkspaceCategory? = nil
    ) throws -> TaskWorkspaceCategory.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        var values = values
        values.title = try UserText.name(values.title, of: .category)
        return values
    }

    func checked(
        _ values: TaskWorkspaceTask.Values,
        for taskID: UUID,
        replacing before: TaskWorkspaceTask? = nil
    ) throws -> TaskWorkspaceTask.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        try requirePlace(for: taskID, parentID: values.parentID, categoryID: values.categoryID)
        if let minutes = values.estimatedMinutes, TaskEstimatePolicy.minuteRange.contains(minutes) == false {
            throw TaskWorkspaceOverlayError.invalidEstimate(minutes)
        }
        let progress = try TaskProgressDraftPersistencePolicy.prepare(
            quantityGoal: values.quantityGoal,
            dailyRecurrence: values.dailyRecurrence
        )
        var values = values
        values.title = try UserText.name(values.title, of: .task)
        values.notes = UserText.note(values.notes) ?? ""
        values.quantityGoal = progress.quantityGoal
        return values
    }

    func checked(
        _ values: TaskWorkspaceChecklistItem.Values,
        replacing before: TaskWorkspaceChecklistItem? = nil
    ) throws -> TaskWorkspaceChecklistItem.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        var values = values
        values.title = try UserText.name(values.title, of: .checklistItem)
        return values
    }

    /// Picks from the catalog, or keeps what the user chose freely.
    func requireVisual(
        icon: (new: String, current: String?),
        color: (new: String, current: String?)
    ) throws {
        guard icon.new == icon.current || SymbolCatalog.symbolNameSet.contains(icon.new) else {
            throw TaskWorkspaceOverlayError.unknownIcon(icon.new)
        }
        guard color.new == color.current || TaskColorPalette.hexValues.contains(color.new) else {
            throw TaskWorkspaceOverlayError.unknownColor(color.new)
        }
    }

    func requirePlace(for taskID: UUID, parentID: UUID?, categoryID: UUID?) throws {
        if let categoryID, category(id: categoryID) == nil {
            throw TaskWorkspaceOverlayError.categoryUnavailable(categoryID)
        }
        guard let parentID else { return }
        guard categoryID == nil else {
            throw TaskWorkspaceOverlayError.childTaskCannotHaveCategory
        }
        _ = try availableTask(parentID)
        let ancestors = path(to: parentID)
        guard ancestors.contains(where: { $0.id == taskID }) == false else {
            throw TaskWorkspaceOverlayError.hierarchyCycle
        }
        guard ancestors.count + subtreeLevels(of: taskID).count - 1 <= Self.maximumAncestorDepth else {
            throw TaskWorkspaceOverlayError.depthExceeded
        }
    }

    /// A task that is neither archived itself nor inside an archived one.
    func availableTask(_ id: UUID) throws -> TaskWorkspaceTask {
        guard let task = task(id: id) else {
            throw TaskWorkspaceOverlayError.taskUnavailable(id)
        }
        guard path(to: id).contains(where: \.isArchived) == false else {
            throw TaskWorkspaceOverlayError.taskArchived(id)
        }
        return task
    }

    func availableChecklistItem(_ id: UUID) throws -> TaskWorkspaceChecklistItem {
        guard let item = checklistItem(id: id) else {
            throw TaskWorkspaceOverlayError.checklistItemUnavailable(id)
        }
        _ = try availableTask(item.taskID)
        return item
    }

    func categories(named title: String) -> [TaskWorkspaceCategory] {
        snapshot.categories.filter {
            $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
    }

    func requireUnusedCategoryName(_ title: String, except id: UUID? = nil) throws {
        if let existing = categories(named: title).first(where: { $0.id != id }) {
            throw TaskWorkspaceOverlayError.categoryAlreadyExists(existing.id)
        }
    }

    // MARK: Tree

    /// The task and its ancestors, nearest first.
    func path(to taskID: UUID) -> [TaskWorkspaceTask] {
        Array(sequence(state: task(id: taskID)) { next in
            defer { next = next?.parentID.flatMap(self.task(id:)) }
            return next
        })
    }

    /// The task, then its children, then theirs.
    func subtreeLevels(of taskID: UUID) -> [[UUID]] {
        var levels: [[UUID]] = []
        var level = [taskID]
        while level.isEmpty == false {
            levels.append(level)
            level = level.flatMap { index.childIDs[$0] ?? [] }
        }
        return levels
    }

    mutating func replaceSnapshot(
        categories: [TaskWorkspaceCategory]? = nil,
        tasks: [TaskWorkspaceTask]? = nil,
        checklistItems: [TaskWorkspaceChecklistItem]? = nil
    ) {
        snapshot = TaskWorkspaceSnapshot(
            categories: categories ?? snapshot.categories,
            tasks: tasks ?? snapshot.tasks,
            checklistItems: checklistItems ?? snapshot.checklistItems
        )
    }
}

private nonisolated extension Array where Element: Identifiable {
    func replacing(_ replacement: Element) -> [Element] {
        map { $0.id == replacement.id ? replacement : $0 }
    }
}
