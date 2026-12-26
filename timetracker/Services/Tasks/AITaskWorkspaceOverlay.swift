import Foundation

/// Why a tool call was refused. The model reads the case name and its IDs.
nonisolated enum AITaskWorkspaceOverlayError: Error, Equatable, Sendable {
    case categoryUnavailable(UUID)
    case categoryNameUnavailable(String)
    case categoryAlreadyExists(UUID)
    case ambiguousCategoryName(categoryIDs: [UUID])
    case taskUnavailable(UUID)
    case checklistItemUnavailable(UUID)
    case taskArchived(UUID)
    case childTaskCannotHaveCategory
    case hierarchyCycle
    case depthExceeded
    case invalidEstimate(Int)
    case unknownIcon(String)
    /// The color is not one of those offered to the model.
    case unknownColor(String)
}

nonisolated enum AITaskWorkspaceOperation: Equatable, Sendable {
    case useExistingCategory(categoryID: UUID)
    case createCategory(AITaskWorkspaceCategory)
    case updateCategory(before: AITaskWorkspaceCategory, after: AITaskWorkspaceCategory)
    case deleteCategory(category: AITaskWorkspaceCategory, affectedRootTaskIDs: [UUID])
    case createTask(AITaskWorkspaceTask)
    case updateTask(before: AITaskWorkspaceTask, after: AITaskWorkspaceTask)
    case archiveTask(before: AITaskWorkspaceTask, after: AITaskWorkspaceTask, affectedDescendantIDs: [UUID])
    /// Only the command line restores tasks.
    case restoreTask(before: AITaskWorkspaceTask, after: AITaskWorkspaceTask)
    case createChecklistItem(AITaskWorkspaceChecklistItem)
    case updateChecklistItem(before: AITaskWorkspaceChecklistItem, after: AITaskWorkspaceChecklistItem)
    case deleteChecklistItem(AITaskWorkspaceChecklistItem)
}

/// The workspace as the model has changed it so far. Nothing here is saved:
/// the user reviews `operations` first.
nonisolated struct AITaskWorkspaceOverlay: Sendable {
    /// Deepest ancestor chain a proposed task may have; matches the number of
    /// path components the task tree displays.
    static let maximumAncestorDepth = TaskTreeService.maximumDisplayedPathComponents

    private(set) var snapshot: AITaskWorkspaceSnapshot {
        didSet { index = Index(snapshot) }
    }

    private(set) var operations: [AITaskWorkspaceOperation] = []
    private var index: Index

    init(snapshot: AITaskWorkspaceSnapshot) {
        self.snapshot = snapshot
        index = Index(snapshot)
    }

    func category(id: UUID) -> AITaskWorkspaceCategory? {
        index.categories[id]
    }

    func task(id: UUID) -> AITaskWorkspaceTask? {
        index.tasks[id]
    }

    func checklistItem(id: UUID) -> AITaskWorkspaceChecklistItem? {
        index.checklistItems[id]
    }

    // MARK: - Categories

    mutating func useExistingCategory(named title: String) throws -> AITaskWorkspaceCategory {
        let title = try UserText.name(title, of: .category)
        let matches = categories(named: title)
        guard let category = matches.first else {
            throw AITaskWorkspaceOverlayError.categoryNameUnavailable(title)
        }
        guard matches.count == 1 else {
            throw AITaskWorkspaceOverlayError.ambiguousCategoryName(categoryIDs: matches.map(\.id))
        }
        operations.append(.useExistingCategory(categoryID: category.id))
        return category
    }

    mutating func createCategory(
        id: UUID = UUID(),
        _ values: AITaskWorkspaceCategory.Values
    ) throws -> AITaskWorkspaceCategory {
        let values = try checked(values)
        try requireUnusedCategoryName(values.title)
        let category = AITaskWorkspaceCategory(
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
        _ values: AITaskWorkspaceCategory.Values
    ) throws -> AITaskWorkspaceCategory {
        guard let before = category(id: id) else {
            throw AITaskWorkspaceOverlayError.categoryUnavailable(id)
        }
        let values = try checked(values, replacing: before)
        if values.title != before.title {
            try requireUnusedCategoryName(values.title, except: id)
        }
        let after = AITaskWorkspaceCategory(id: id, values: values, sortOrder: before.sortOrder)
        guard after != before else { return before }
        replaceSnapshot(categories: snapshot.categories.replacing(after))
        operations.append(.updateCategory(before: before, after: after))
        return after
    }

    mutating func deleteCategory(id: UUID) throws -> AITaskWorkspaceCategory {
        guard let category = category(id: id) else {
            throw AITaskWorkspaceOverlayError.categoryUnavailable(id)
        }
        var tasks = snapshot.tasks
        for index in tasks.indices where tasks[index].categoryID == id {
            tasks[index].categoryID = nil
        }
        operations.append(.deleteCategory(
            category: category,
            affectedRootTaskIDs: snapshot.tasks.filter { $0.categoryID == id }.map(\.id).sorted()
        ))
        replaceSnapshot(categories: snapshot.categories.filter { $0.id != id }, tasks: tasks)
        return category
    }

    // MARK: - Tasks

    mutating func createTask(
        id: UUID = UUID(),
        _ values: AITaskWorkspaceTask.Values
    ) throws -> AITaskWorkspaceTask {
        let siblings = snapshot.tasks.filter { $0.parentID == values.parentID }
        var task = try AITaskWorkspaceTask(
            id: id,
            values: checked(values, for: id),
            sortOrder: SortOrderPolicy.after(siblings.map(\.sortOrder).max())
        )
        replaceSnapshot(tasks: snapshot.tasks + [task])
        task.path = index.tasks[id]?.path ?? task.path
        operations.append(.createTask(task))
        return task
    }

    mutating func updateTask(id: UUID, _ values: AITaskWorkspaceTask.Values) throws -> AITaskWorkspaceTask {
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
        var after = try AITaskWorkspaceTask(id: id, values: checked(values, for: id, replacing: before), sortOrder: before.sortOrder)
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

    /// The only way to remove a task. It stays in the workspace, so the review
    /// can describe it and its subtasks.
    mutating func archiveTask(id: UUID) throws -> AITaskWorkspaceTask {
        guard let before = task(id: id) else {
            throw AITaskWorkspaceOverlayError.taskUnavailable(id)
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
    mutating func restoreTask(id: UUID) throws -> AITaskWorkspaceTask {
        guard let before = task(id: id) else {
            throw AITaskWorkspaceOverlayError.taskUnavailable(id)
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
        _ values: AITaskWorkspaceChecklistItem.Values
    ) throws -> AITaskWorkspaceChecklistItem {
        _ = try availableTask(taskID)
        let siblings = snapshot.checklistItems.filter { $0.taskID == taskID }
        let item = try AITaskWorkspaceChecklistItem(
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
        _ values: AITaskWorkspaceChecklistItem.Values
    ) throws -> AITaskWorkspaceChecklistItem {
        let before = try availableChecklistItem(id)
        let after = try AITaskWorkspaceChecklistItem(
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

    mutating func deleteChecklistItem(id: UUID) throws -> AITaskWorkspaceChecklistItem {
        let item = try availableChecklistItem(id)
        replaceSnapshot(checklistItems: snapshot.checklistItems.filter { $0.id != id })
        operations.append(.deleteChecklistItem(item))
        return item
    }
}

// MARK: - Checks

private nonisolated extension AITaskWorkspaceOverlay {
    /// Lookups, rebuilt once per change.
    struct Index {
        let categories: [UUID: AITaskWorkspaceCategory]
        let tasks: [UUID: AITaskWorkspaceTask]
        let checklistItems: [UUID: AITaskWorkspaceChecklistItem]
        let childIDs: [UUID: [UUID]]

        init(_ snapshot: AITaskWorkspaceSnapshot) {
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
        _ values: AITaskWorkspaceCategory.Values,
        replacing before: AITaskWorkspaceCategory? = nil
    ) throws -> AITaskWorkspaceCategory.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        var values = values
        values.title = try UserText.name(values.title, of: .category)
        return values
    }

    func checked(
        _ values: AITaskWorkspaceTask.Values,
        for taskID: UUID,
        replacing before: AITaskWorkspaceTask? = nil
    ) throws -> AITaskWorkspaceTask.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        try requirePlace(for: taskID, parentID: values.parentID, categoryID: values.categoryID)
        if let minutes = values.estimatedMinutes, TaskEstimatePolicy.minuteRange.contains(minutes) == false {
            throw AITaskWorkspaceOverlayError.invalidEstimate(minutes)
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
        _ values: AITaskWorkspaceChecklistItem.Values,
        replacing before: AITaskWorkspaceChecklistItem? = nil
    ) throws -> AITaskWorkspaceChecklistItem.Values {
        try requireVisual(icon: (values.iconName, before?.iconName), color: (values.colorHex, before?.colorHex))
        var values = values
        values.title = try UserText.name(values.title, of: .checklistItem)
        return values
    }

    /// The model picks from the catalog, or keeps what the user chose freely.
    func requireVisual(
        icon: (new: String, current: String?),
        color: (new: String, current: String?)
    ) throws {
        guard icon.new == icon.current || SymbolCatalog.symbolNameSet.contains(icon.new) else {
            throw AITaskWorkspaceOverlayError.unknownIcon(icon.new)
        }
        guard color.new == color.current || TaskColorPalette.hexValues.contains(color.new) else {
            throw AITaskWorkspaceOverlayError.unknownColor(color.new)
        }
    }

    func requirePlace(for taskID: UUID, parentID: UUID?, categoryID: UUID?) throws {
        if let categoryID, category(id: categoryID) == nil {
            throw AITaskWorkspaceOverlayError.categoryUnavailable(categoryID)
        }
        guard let parentID else { return }
        guard categoryID == nil else {
            throw AITaskWorkspaceOverlayError.childTaskCannotHaveCategory
        }
        _ = try availableTask(parentID)
        let ancestors = path(to: parentID)
        guard ancestors.contains(where: { $0.id == taskID }) == false else {
            throw AITaskWorkspaceOverlayError.hierarchyCycle
        }
        guard ancestors.count + subtreeLevels(of: taskID).count - 1 <= Self.maximumAncestorDepth else {
            throw AITaskWorkspaceOverlayError.depthExceeded
        }
    }

    /// A task that is neither archived itself nor inside an archived one.
    func availableTask(_ id: UUID) throws -> AITaskWorkspaceTask {
        guard let task = task(id: id) else {
            throw AITaskWorkspaceOverlayError.taskUnavailable(id)
        }
        guard path(to: id).contains(where: \.isArchived) == false else {
            throw AITaskWorkspaceOverlayError.taskArchived(id)
        }
        return task
    }

    func availableChecklistItem(_ id: UUID) throws -> AITaskWorkspaceChecklistItem {
        guard let item = checklistItem(id: id) else {
            throw AITaskWorkspaceOverlayError.checklistItemUnavailable(id)
        }
        _ = try availableTask(item.taskID)
        return item
    }

    func categories(named title: String) -> [AITaskWorkspaceCategory] {
        snapshot.categories.filter {
            $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
    }

    func requireUnusedCategoryName(_ title: String, except id: UUID? = nil) throws {
        if let existing = categories(named: title).first(where: { $0.id != id }) {
            throw AITaskWorkspaceOverlayError.categoryAlreadyExists(existing.id)
        }
    }

    // MARK: Tree

    /// The task and its ancestors, nearest first.
    func path(to taskID: UUID) -> [AITaskWorkspaceTask] {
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
        categories: [AITaskWorkspaceCategory]? = nil,
        tasks: [AITaskWorkspaceTask]? = nil,
        checklistItems: [AITaskWorkspaceChecklistItem]? = nil
    ) {
        snapshot = AITaskWorkspaceSnapshot(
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
