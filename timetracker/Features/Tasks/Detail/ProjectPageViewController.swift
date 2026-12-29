import UIKit

/// Editable project/task page modeled on Superlist and the Today page:
/// inline header (checkbox, title, symbol, attribute chips, timer, notes),
/// editable mixed document body (headings, text, nested subtasks), collapsible
/// completed rows, checklist, collapsible Past Occurrences, and collapsible Time & Records.
final class ProjectPageViewController: PageEditorViewController {
    private static let headerSectionID = "project.header"
    private static let headerRowID = "project.header.row"
    private static let completedSectionID = "project.completed"
    private static let completedRowPrefix = "project.completed."
    private static let hideCompletedDefaultsKey = "project.hideCompletedTaskIDs"

    let taskID: UUID
    private let returnDestination: TimeTrackerStore.DesktopDestination
    let session: TaskEditorSession
    private let registrationID = UUID()
    private lazy var checklistSectionController = ProjectChecklistSection(session: session, page: self)
    var range = AnalyticsRange.week

    private var showsChecklistSection = false
    private var isAddingNotes = false
    private var isCompletedExpanded = false
    var isTimeAndRecordsExpanded = false
    var isPastOccurrencesExpanded = false

    private var editingTitleText: String?
    private var editingNotesText: String?
    private var titleUndoBaseline: String?
    private var notesUndoBaseline: String?
    private var pendingHeaderSave: Task<Void, Never>?
    private var pendingChecklistSave: Task<Void, Never>?
    private var hiddenCompletedTasks: [TaskNode] = []
    private struct HeaderRowKey: Hashable {
        let taskID: UUID
        let title: String
        let isCompleted: Bool
        let visual: TaskVisualPresentation
        let timerKind: TaskTimerActionKind?
        let runningSince: Date?
        let notes: String
        let showsNotes: Bool
        let revision: UInt64
    }

    private var isShowingFavorited: Bool?

    private lazy var favoriteItem = UIBarButtonItem(
        image: UIImage(systemName: "star"),
        primaryAction: UIAction { [weak self] _ in self?.toggleFavorite() }
    )

    private lazy var moreItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] in $0(self?.headerMenuElements ?? []) },
            ])
        )
        item.accessibilityLabel = AppStrings.localized("common.more")
        item.accessibilityIdentifier = "project.menu.more"
        return item
    }()

    private lazy var multiSelectToolbar = TaskMultiSelectToolbar(
        context: context,
        presenter: self,
        selectedTasks: { [weak self] in self?.selectedMultiSelectTasks() ?? [] },
        onExit: { [weak self] in self?.setMultiSelecting(false) }
    )

    override var supportsMultiSelect: Bool { true }
    override var supportsIndentation: Bool { true }
    override var showsAttributeChipsForEditingTask: Bool { true }
    override var documentVerticalInsets: (top: CGFloat, bottom: CGFloat)? { (top: 4, bottom: 48) }

    private var isHidingCompleted: Bool {
        get {
            let stored = UserDefaults.standard.stringArray(forKey: Self.hideCompletedDefaultsKey) ?? []
            return stored.contains(taskID.uuidString)
        }
        set {
            var set = Set(UserDefaults.standard.stringArray(forKey: Self.hideCompletedDefaultsKey) ?? [])
            if newValue { set.insert(taskID.uuidString) } else { set.remove(taskID.uuidString) }
            UserDefaults.standard.set(Array(set), forKey: Self.hideCompletedDefaultsKey)
        }
    }

    init(context: SceneContext, task: TaskNode, returnDestination: TimeTrackerStore.DesktopDestination) {
        taskID = task.id
        self.returnDestination = returnDestination
        session = TaskEditorSession(store: context.store, initialDraft: context.store.editorDraft(for: task))
        super.init(context: context, appearance: .insetGrouped)
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.backButtonTitle = task.title
        checklistSectionController.onCommit = { [weak self] in _ = self?.saveChecklistNow() }
        checklistSectionController.onTyping = { [weak self] in self?.scheduleChecklistSave() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.selfSizingInvalidation = .enabled
        view.backgroundColor = .systemBackground
        collectionView.accessibilityIdentifier = "task.detail"
        favoriteItem.accessibilityIdentifier = "project.nav.favorite"
        navigationItem.rightBarButtonItems = [moreItem, favoriteItem]
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProjectWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        context.presentationRouter.registerOpenTaskDetailSave(id: registrationID, taskID: taskID) { [weak self] in
            self?.saveNow() ?? true
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        _ = saveHeaderNow()
        _ = saveChecklistNow()
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        _ = saveNow()
        let stack = navigationController?.viewControllers ?? []
        if stack.contains(self) == false || stack.last === self {
            context.presentationRouter.unregisterOpenTaskDetailSave(id: registrationID)
        }
    }

    @objc private func handleProjectWillResignActive() {
        _ = saveHeaderNow()
        _ = saveChecklistNow()
    }

    override func updateProperties() {
        if let task = store.task(for: taskID) {
            if navigationItem.backButtonTitle != task.title {
                navigationItem.backButtonTitle = task.title
            }
            updateFavoriteButton(for: task)
            session.synchronize()
        }
        super.updateProperties()
    }

    // MARK: - Saving (Header, Checklist, Body)

    /// Saves any pending title, notes, checklist, and body edits.
    @discardableResult
    func saveNow() -> Bool {
        let headerOK = saveHeaderNow()
        let checklistOK = saveChecklistNow()
        let bodyOK = settle()
        return headerOK && checklistOK && bodyOK
    }

    @discardableResult
    private func saveHeaderNow() -> Bool {
        pendingHeaderSave?.cancel()
        pendingHeaderSave = nil
        guard let task = store.task(for: taskID), store.isTaskDetailRouteValid(taskID) else { return true }

        let stored = store.editorDraft(for: task)
        var draft = stored
        var changed = false

        if let editingTitleText {
            let cleaned = UserText.singleLine(editingTitleText)
            if cleaned.isEmpty {
                return false
            }
            if cleaned != stored.title {
                draft.title = cleaned
                changed = true
            }
        }

        if let editingNotesText {
            let normalizedNew = UserText.note(editingNotesText) ?? ""
            let normalizedOld = UserText.note(stored.notes) ?? ""
            if normalizedNew != normalizedOld {
                draft.notes = normalizedNew
                changed = true
            }
        }

        guard changed else { return true }
        return context.feedbackRouter.perform {
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        } != nil
    }

    @discardableResult
    private func saveChecklistNow() -> Bool {
        pendingChecklistSave?.cancel()
        pendingChecklistSave = nil
        guard session.hasUnsavedChanges, store.isTaskDetailRouteValid(taskID) else { return true }
        guard session.isValid else { return false }
        let saved = context.feedbackRouter.perform {
            try session.save(selectsSavedTask: false)
        } != nil
        reload()
        return saved
    }

    private func scheduleChecklistSave() {
        pendingChecklistSave?.cancel()
        pendingChecklistSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { _ = self?.saveChecklistNow() }
        }
    }

    private func scheduleHeaderSave() {
        pendingHeaderSave?.cancel()
        pendingHeaderSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { _ = self?.saveHeaderNow() }
        }
    }

    override func willChangeMultiSelecting(_ isMultiSelecting: Bool) {
        if isMultiSelecting {
            _ = saveHeaderNow()
            _ = saveChecklistNow()
        }
        super.willChangeMultiSelecting(isMultiSelecting)
    }

    override func didChangeMultiSelecting(_ isMultiSelecting: Bool) {
        if isMultiSelecting {
            navigationItem.hidesBackButton = true
            navigationItem.rightBarButtonItems = [multiSelectToolbar.doneItem]
            bottomBar = multiSelectToolbar.bar
        } else {
            title = nil
            navigationItem.hidesBackButton = false
            navigationItem.rightBarButtonItems = [moreItem, favoriteItem]
        }
    }

    override func editingSelectionDidChange() {
        guard isMultiSelecting else { return }
        multiSelectToolbar.update()
    }

    private func selectedMultiSelectTasks() -> [TaskNode] {
        var seen = Set<UUID>()
        var result: [TaskNode] = []
        for rowID in selectedEditingRowIDs {
            guard let id = Self.subtaskID(fromRowID: rowID),
                  seen.insert(id).inserted,
                  let task = store.task(for: id)
            else { continue }
            result.append(task)
        }
        return result
    }

    private static func subtaskID(fromRowID rowID: String) -> UUID? {
        if let id = lineID(from: rowID) { return id }
        if rowID.hasPrefix(completedRowPrefix) {
            return UUID(uuidString: String(rowID.dropFirst(completedRowPrefix.count)))
        }
        return nil
    }

    // MARK: - Sections

    override func makeSections() -> [ListSection] {
        guard let task = store.task(for: taskID) else { return [] }
        let isLive = store.hasActiveTimer(inTaskSubtree: taskID)
        let workedSeconds = store.liveWorkedSeconds(for: taskID, at: clock.now)
        clock.refresh(isLive: isLive, showsSeconds: isLive && workedSeconds < 60)

        var sections: [ListSection] = [
            headerSection(for: task),
            documentSection(),
        ]

        if isHidingCompleted, hiddenCompletedTasks.isEmpty == false {
            sections.append(completedSection())
        }

        var lowerSections: [ListSection] = []
        if let quickQuantity = directQuantityRecordSection(for: task) {
            lowerSections.append(quickQuantity)
        }
        if session.draft.checklistItems.isEmpty == false || showsChecklistSection {
            lowerSections.append(checklistSectionController.section)
        }
        if let pastOccurrences = pastOccurrencesSection(for: task) {
            lowerSections.append(pastOccurrences)
        }
        lowerSections.append(timeAndRecordsToggleSection(workedSeconds: workedSeconds, isLive: isLive))
        if isTimeAndRecordsExpanded {
            lowerSections += quantitySections
            if let forecast = forecastSection { lowerSections.append(forecast) }
            lowerSections += analyticsSections(task)
            lowerSections.append(heatmapSection(for: task))
        }

        for index in lowerSections.indices {
            lowerSections[index].backgroundColor = .secondarySystemBackground
        }
        sections += lowerSections
        return sections
    }

    private func headerSection(for task: TaskNode) -> ListSection {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let draft = store.editorDraft(for: task)
        let visual = TaskVisualPresentation(iconName: draft.iconName, colorHex: draft.colorHex)
        let activeSegment = store.activeSegment(for: actionTask.id)
        let timerState = taskTimerState(for: actionTask, isCompleted: actionTask.isCompleted)
        let titleText = editingTitleText ?? task.title
        let notesText = editingNotesText ?? (task.notes ?? "")
        let showsNotes = isAddingNotes || UserText.note(notesText) != nil

        let content = ProjectHeaderView.Content(
            taskID: task.id,
            title: titleText,
            isCompleted: actionTask.isCompleted,
            visual: visual,
            attributeValues: TaskAttributeValues(draft: draft),
            attributeContext: TaskAttributeContext(draft: draft, store: store),
            timerKind: timerState.timerKind,
            runningSince: activeSegment?.startedAt,
            notes: notesText,
            showsNotes: showsNotes,
            presenter: self,
            undoManager: undoManager,
            onToggleCompletion: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                TaskActions.toggleCompleted([latest], in: context, presenter: self)
            },
            onTitleBegin: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                titleUndoBaseline = latest.title
                editingTitleText = latest.title
            },
            onTitleChange: { [weak self] text in
                guard let self else { return }
                editingTitleText = text
                scheduleHeaderSave()
            },
            onTitleReturn: { [weak self] in
                guard let self else { return }
                finishTitleEditing()
                focusFirstBodyLine()
            },
            onTitleEnd: { [weak self] in
                self?.finishTitleEditing()
            },
            onSymbolTap: { [weak self] in
                self?.openHeaderSymbolPicker()
            },
            onAttributesChange: { [weak self] nextValues in
                self?.applyAttributes(nextValues, toTaskID: task.id)
            },
            onSkipLatestOccurrence: { [weak self] occurrenceID in
                self?.setOccurrenceSkipped(taskID: occurrenceID, isSkipped: true)
            },
            onTimerTap: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                context.toggleTimer(for: store.rowActionTarget(for: latest).actionTask)
            },
            onStartAlongside: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                context.start(store.rowActionTarget(for: latest).actionTask, alongside: true)
            },
            onNotesBegin: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                notesUndoBaseline = latest.notes ?? ""
                editingNotesText = latest.notes ?? ""
            },
            onNotesChange: { [weak self] text in
                guard let self else { return }
                editingNotesText = text
                scheduleHeaderSave()
            },
            onNotesEnd: { [weak self] in
                self?.finishNotesEditing()
            }
        )

        var row = ListRow(
            id: Self.headerRowID,
            content: HeaderRowKey(
                taskID: task.id,
                title: titleText,
                isCompleted: actionTask.isCompleted,
                visual: visual,
                timerKind: timerState.timerKind,
                runningSince: activeSegment?.startedAt,
                notes: notesText,
                showsNotes: showsNotes,
                revision: store.taskReadModelRevision
            ),
            configuration: { _ in
                ViewConfiguration<ProjectHeaderView>(insets: .zero) { view in
                    view.configure(content)
                }
            }
        )
        row.isReorderable = false
        var section = ListSection(id: Self.headerSectionID, rows: [row], appearance: .plain)
        section.verticalInsets = (top: 4, bottom: 8)
        return section
    }

    private func completedSection() -> ListSection {
        let countTitle = String.localizedStringWithFormat(
            AppStrings.localized("tasks.completed.countFormat"),
            hiddenCompletedTasks.count
        )
        var toggleRow = ListRow(
            id: "project.completed.toggle",
            content: [countTitle, isCompletedExpanded.description],
            configuration: { state in
                var config = UIListContentConfiguration.cell()
                config.text = countTitle
                config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                config.textProperties.color = .secondaryLabel
                config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
                return config.updated(for: state)
            },
            isExpanded: isCompletedExpanded,
            background: { _ in .clear() },
            onSelect: { [weak self] in
                self?.isCompletedExpanded.toggle()
                self?.reload()
            }
        )
        toggleRow.isReorderable = false
        toggleRow.accessibilityHint = AppStrings.localized(isCompletedExpanded ? "tasks.collapse" : "tasks.expand")

        var rows = [toggleRow]
        if isCompletedExpanded {
            rows += hiddenCompletedTasks.map(completedTaskRow)
        }
        var section = ListSection(id: Self.completedSectionID, rows: rows, appearance: .plain)
        section.verticalInsets = (top: 0, bottom: 20)
        return section
    }

    private func completedTaskRow(_ task: TaskNode) -> ListRow {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let completedText = actionTask.completedAt.map { Self.completedTimestampText($0) } ?? ""
        let content = ProjectCompletedRowView.Content(
            taskID: task.id,
            title: task.title,
            colorHex: task.colorHex ?? ChecklistVisualSanitizer.defaultColor,
            completedText: completedText
        )
        let rowID = "\(Self.completedRowPrefix)\(task.id.uuidString)"
        let menu = taskRowMenuActions(for: task, rowID: rowID)
        let leading = [openRowAction(for: task.id)]
        let trailing = taskRowTrailingSwipeActions(for: task)

        var row = ListRow(
            id: rowID,
            content: [AnyHashable(content), menu.map(\.title)],
            configuration: { [weak self] _ in
                ViewConfiguration<ProjectCompletedRowView>(
                    insets: .init(top: 0, leading: 12, bottom: 0, trailing: 12)
                ) { view in
                    view.configure(content)
                    view.onToggle = {
                        guard let self, let latest = self.store.task(for: task.id) else { return }
                        TaskActions.toggleCompleted([latest], in: self.context, presenter: self)
                    }
                }
            },
            background: { _ in .clear() },
            onSelect: { [weak self] in
                self?.openSubtask(task.id)
            }
        )
        row.isReorderable = false
        row.isSelectableInEditingMode = true
        row.editingAccessibilityLabel = task.title
        row.leadingSwipe = leading
        row.trailingSwipe = trailing
        row.menu = menu
        return row
    }

    private func heatmapSection(for task: TaskNode) -> ListSection {
        let ownerID = store.todayHeatmapOwnerTaskID(for: taskID)
        let selected = store.todayHeatmapSelectedTaskIDs
        let isTracking = ownerID.map(selected.contains) ?? false
        let isAvailable = ownerID.map(store.todayHeatmapSelectableTaskIDs.contains) ?? false
        let isLimitReached = selected.count >= AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount && !isTracking
        let isOccurrence = ownerID != nil && ownerID != taskID
        var rows = [ListRow.toggle(
            id: "heatmap.toggle",
            title: AppStrings.localized(
                isOccurrence ? "task.detail.heatmap.recurringToggle" : "task.detail.heatmap.toggle"
            ),
            isOn: isTracking,
            isEnabled: isAvailable && isLimitReached == false
        ) { [weak self, context, taskID] isOn in
            context.feedbackRouter.perform { try context.store.setTodayHeatmapTrackingEnabled(isOn, for: taskID) }
            self?.reload()
        }]
        if isTracking {
            let colorHex = ownerID.flatMap(store.task(for:))?.colorHex ?? task.colorHex ?? ChecklistVisualSanitizer.defaultColor
            rows.append(.control(
                id: "heatmap.palette",
                title: AppStrings.localized("task.detail.heatmap.palette"),
                make: { ActivityHeatmapPaletteView() }
            ) { (palette: ActivityHeatmapPaletteView) in
                palette.configure(colorHex: colorHex)
            })
        }
        let footer = if isAvailable == false {
            "unavailable"
        } else if isLimitReached {
            "limitReached"
        } else {
            isOccurrence ? "recurringFooter" : "footer"
        }
        return ListSection(
            id: "heatmap",
            header: AppStrings.localized("task.detail.heatmap.title"),
            footer: AppStrings.localized("task.detail.heatmap.\(footer)"),
            rows: rows
        )
    }

    // MARK: - PageEditorViewController Overrides

    override func storedLines() -> [PageEditorLine] {
        guard let project = store.task(for: taskID) else {
            hiddenCompletedTasks = []
            return []
        }

        let hideCompleted = isHidingCompleted
        var hidden: [TaskNode] = []

        func directSubtasks(of parent: TaskNode) -> [TaskNode] {
            store.children(of: parent).filter { store.isGeneratedRecurrenceTask(taskID: $0.id) == false }
        }

        func isTaskDone(_ node: TaskNode) -> Bool {
            store.rowActionTarget(for: node).actionTask.isCompleted
        }

        var openDescendantCache: [UUID: Bool] = [:]
        func hasOpenDescendant(_ node: TaskNode) -> Bool {
            if let cached = openDescendantCache[node.id] { return cached }
            let result = directSubtasks(of: node).contains { child in
                !isTaskDone(child) || hasOpenDescendant(child)
            }
            openDescendantCache[node.id] = result
            return result
        }

        func collectHiddenSubtree(_ node: TaskNode) {
            hidden.append(node)
            for child in directSubtasks(of: node) {
                collectHiddenSubtree(child)
            }
        }

        var result: [PageEditorLine] = []

        func appendTask(_ node: TaskNode, parentLineID: UUID?) {
            if hideCompleted, isTaskDone(node), hasOpenDescendant(node) == false {
                collectHiddenSubtree(node)
                return
            }
            result.append(makeEditorLine(for: node, parentLineID: parentLineID))
            for child in directSubtasks(of: node) {
                appendTask(child, parentLineID: node.id)
            }
        }

        enum TopItem {
            case task(TaskNode)
            case pageLine(PageLine)

            var orderKey: (Double, Date, UUID) {
                switch self {
                case let .task(node): (node.sortOrder, node.createdAt, node.id)
                case let .pageLine(line): (line.sortOrder, line.createdAt, line.id)
                }
            }
        }

        let topItems: [TopItem] = directSubtasks(of: project).map(TopItem.task)
            + store.visiblePageLines(forProjectID: taskID).map(TopItem.pageLine)

        for item in topItems.sorted(by: { $0.orderKey < $1.orderKey }) {
            switch item {
            case let .task(node):
                appendTask(node, parentLineID: nil)
            case let .pageLine(line):
                result.append(PageEditorLine(
                    id: line.id,
                    kind: line.kind,
                    text: line.text,
                    sortOrder: line.sortOrder,
                    taskID: nil,
                    parentID: nil
                ))
            }
        }

        hiddenCompletedTasks = hidden.sorted { lhs, rhs in
            let lhsDate = store.rowActionTarget(for: lhs).actionTask.completedAt ?? .distantPast
            let rhsDate = store.rowActionTarget(for: rhs).actionTask.completedAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.id < rhs.id
        }
        return result
    }

    override func save(
        from old: [PageEditorLine],
        to new: [PageEditorLine],
        editing: UUID?,
        discarding: Set<UUID>
    ) -> Set<UUID>? {
        let projectID = taskID
        return context.feedbackRouter.perform {
            try store.savePageLines(page: .project(projectID), from: old, to: new, editing: editing, discarding: discarding)
        }
    }

    override func reorderLines(_ ids: [UUID], movedID: UUID?) -> [PageEditorLine] {
        lines.reorderedHierarchical(ids, movedID: movedID)
    }

    override func canConvertOrRemoveLine(_ line: PageEditorLine) -> Bool {
        guard let id = line.taskID, let task = store.task(for: id) else { return true }
        return store.taskHasEditorProtectedContent(task) == false
    }

    override func toggleCompletion(_ line: PageEditorLine) {
        guard let id = line.taskID, let task = store.task(for: id) else { return }
        TaskActions.toggleCompleted([task], in: context, presenter: self)
    }

    override func attributeChips(for line: PageEditorLine) -> PageLineAttributeChips? {
        guard line.kind == .task,
              let id = line.taskID,
              !line.isBlank,
              let task = store.task(for: id)
        else { return nil }
        let draft = store.editorDraft(for: task)
        return PageLineAttributeChips(
            taskID: id,
            values: TaskAttributeValues(draft: draft),
            context: TaskAttributeContext(draft: draft, store: store),
            presenter: self,
            onChange: { [weak self] nextValues in
                self?.applyAttributes(nextValues, toTaskID: id)
            },
            onSkipLatestOccurrence: { [weak self] occurrenceID in
                self?.setOccurrenceSkipped(taskID: occurrenceID, isSkipped: true)
            }
        )
    }

    override func actions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else { return [] }
        return taskRowMenuActions(for: task, rowID: Self.rowID(for: line.id))
    }

    override func leadingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, store.task(for: id) != nil else { return [] }
        return [openRowAction(for: id)]
    }

    override func trailingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else {
            return [RowAction(title: AppStrings.delete, symbol: "trash", tint: .systemRed) { [weak self] in
                self?.commit { $0.removing(lineID: line.id) }
            }]
        }
        return taskRowTrailingSwipeActions(for: task)
    }

    // MARK: - Subtask Line Construction & Actions

    private func makeEditorLine(for task: TaskNode, parentLineID: UUID?) -> PageEditorLine {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isCompleted = actionTask.isCompleted
        let timer = taskTimerState(for: actionTask, isCompleted: isCompleted)

        return PageEditorLine(
            id: task.id,
            kind: .task,
            text: task.title,
            sortOrder: task.sortOrder,
            taskID: task.id,
            parentID: parentLineID,
            task: .init(
                title: task.title,
                isCompleted: isCompleted,
                colorHex: task.colorHex,
                details: attributeDetails(for: task, actionTask: actionTask),
                reason: nil,
                timerKind: timer.timerKind,
                runningSince: timer.runningSince,
                isNext: false,
                runningIdentifier: timer.runningIdentifier
            )
        )
    }

    private func attributeDetails(for task: TaskNode, actionTask: TaskNode) -> [String] {
        let now = clock.now
        var details: [String] = []
        if let start = TaskAttributeFormatter.startDayText(dayKey: task.startDayKey, now: now) {
            details.append(start)
        }
        if let dueAt = task.dueAt {
            details.append(TaskAttributeFormatter.dueText(date: dueAt, now: now))
        }
        if let remindAt = task.remindAt {
            details.append(TaskAttributeFormatter.remindText(date: remindAt, now: now))
        }
        if let recurrence = store.recurrenceSummary(forTemplateTaskID: task.id), recurrence.isEnabled {
            details.append(recurrence.summaryText)
        }
        if let minutes = TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds).map({ $0 / 60 }),
           let estimate = TaskAttributeFormatter.estimateText(minutes: minutes)
        {
            details.append(estimate)
        }
        let quantityState = {
            let actionState = store.taskQuantityProgressReadState(for: actionTask.id)
            if case .available = actionState { return actionState }
            return store.taskQuantityProgressReadState(for: task.id)
        }()
        if case let .available(progress) = quantityState {
            details.append(TaskAttributeFormatter.quantityText(
                goal: TaskQuantityGoalDraft(targetAmount: Int(progress.targetAmount), unitLabel: progress.unitLabel),
                totalAmount: progress.totalAmount
            ))
        }
        let checklist = store.checklistItems(for: task.id)
        if checklist.isEmpty == false {
            let done = checklist.count(where: \.isCompleted)
            details.append(String(format: AppStrings.localized("checklist.progressFormat"), done, checklist.count))
        }
        return details
    }

    /// Ends inline editing, flushes pending changes, and runs `action` with the
    /// latest `TaskNode` for `targetID` if it still exists.
    private func performAfterSettling(
        on targetID: UUID,
        savesAll: Bool = false,
        _ action: (ProjectPageViewController, TaskNode) -> Void
    ) {
        view.endEditing(true)
        if savesAll {
            _ = saveNow()
        } else {
            settle()
        }
        guard let latest = store.task(for: targetID) else { return }
        action(self, latest)
    }

    private func openRowAction(for subtaskID: UUID) -> RowAction {
        RowAction(
            title: AppStrings.localized("page.menu.openTask"),
            swipeTitle: AppStrings.localized("project.swipe.open"),
            symbol: "arrow.up.forward.square",
            allowsFullSwipe: true,
            tint: UIColor(resource: .accent)
        ) { [weak self] in
            self?.openSubtask(subtaskID)
        }
    }

    private func taskRowTrailingSwipeActions(for task: TaskNode) -> [RowAction] {
        let isBlocked = store.hasActiveTimer(inTaskSubtree: task.id)
        let delete = RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false,
            allowsFullSwipe: false,
            tint: .systemRed
        ) { [weak self] in
            self?.performAfterSettling(on: task.id) { page, latest in
                TaskActions.confirmDelete([latest], in: page.context, presenter: page)
            }
        }
        let move = RowAction(
            title: AppStrings.localized("tasks.action.move"),
            swipeTitle: AppStrings.localized("project.swipe.move"),
            symbol: "folder",
            allowsFullSwipe: false,
            tint: .systemIndigo
        ) { [weak self] in
            self?.performAfterSettling(on: task.id) { page, latest in
                TaskActions.presentMove(for: [latest], in: page.context, presenter: page)
            }
        }
        return [delete, move].filter(\.isEnabled)
    }

    private func taskRowMenuActions(for task: TaskNode, rowID: String) -> [RowAction] {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isBlocked = store.hasActiveTimer(inTaskSubtree: task.id)

        var items: [RowAction] = [
            openRowAction(for: task.id),
            RowAction(
                title: AppStrings.localized(actionTask.isCompleted ? "task.action.reopen" : "task.action.complete"),
                symbol: actionTask.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
            ) { [weak self] in
                self?.performAfterSettling(on: task.id) { page, latest in
                    TaskActions.toggleCompleted([latest], in: page.context, presenter: page)
                }
            },
            RowAction(
                title: AppStrings.localized("tasks.action.select"),
                symbol: "checkmark.square"
            ) { [weak self] in
                self?.setMultiSelecting(true, initialRowID: rowID)
            },
        ]

        if let skip = skipActionState(for: task) {
            items.append(RowAction(
                title: AppStrings.localized(skip.isSkipped ? "project.menu.undoSkip" : "task.attr.repeat.skipThis"),
                symbol: skip.isSkipped ? "arrow.uturn.backward" : "forward.end"
            ) { [weak self] in
                self?.setOccurrenceSkipped(taskID: skip.occurrenceTaskID, isSkipped: skip.isSkipped == false)
            })
        }

        items += [
            RowAction(
                title: AppStrings.localized("tasks.action.move"),
                symbol: "folder"
            ) { [weak self] in
                self?.performAfterSettling(on: task.id) { page, latest in
                    TaskActions.presentMove(for: [latest], in: page.context, presenter: page)
                }
            },
            RowAction(
                title: AppStrings.localized("task.action.archive"),
                symbol: "archivebox",
                isEnabled: isBlocked == false
            ) { [weak self] in
                self?.performAfterSettling(on: task.id) { page, latest in
                    TaskActions.archive([latest], in: page.context, presenter: page)
                }
            },
            RowAction(
                title: AppStrings.delete,
                symbol: "trash",
                isDestructive: true,
                isEnabled: isBlocked == false
            ) { [weak self] in
                self?.performAfterSettling(on: task.id) { page, latest in
                    TaskActions.confirmDelete([latest], in: page.context, presenter: page)
                }
            },
        ]
        return items
    }

    func openSubtask(_ subtaskID: UUID) {
        performAfterSettling(on: subtaskID, savesAll: true) { page, latest in
            page.store.openTaskDetail(latest.id, in: page.returnDestination, fromTask: page.taskID)
        }
    }

    // MARK: - Header Actions, Nav Bar & Undo

    private func updateFavoriteButton(for task: TaskNode) {
        let target = store.rowActionTarget(for: task)
        let isFavorited = store.isFavorited(target)
        guard isShowingFavorited != isFavorited else { return }
        isShowingFavorited = isFavorited
        favoriteItem.image = UIImage(systemName: isFavorited ? "star.fill" : "star")
        favoriteItem.tintColor = isFavorited ? .systemOrange : nil
        favoriteItem.accessibilityLabel = AppStrings.localized(
            isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite"
        )
    }

    private func toggleFavorite() {
        guard let task = store.task(for: taskID) else { return }
        let target = store.rowActionTarget(for: task)
        let previousIDs = store.quickStartTaskIDs
        let isFavorited = store.isFavorited(target)
        let nextIDs: [UUID] = if isFavorited {
            previousIDs.filter { $0 != target.favoriteTaskID && $0 != target.displayTask.id }
        } else {
            previousIDs + [target.favoriteTaskID]
        }
        guard context.feedbackRouter.perform({ try store.setQuickStartTaskIDs(nextIDs) }) != nil else { return }
        let messageKey = isFavorited ? "tasks.undo.unfavoritedFormat" : "tasks.undo.favoritedFormat"
        UndoToast.show(
            in: self,
            message: String(format: AppStrings.localized(messageKey), target.displayTask.title),
            actionName: AppStrings.localized(isFavorited ? "tasks.action.unfavorite" : "tasks.action.favorite")
        ) { [context] in
            context.feedbackRouter.perform { try context.store.setQuickStartTaskIDs(previousIDs) }
        }
    }

    private var headerMenuElements: [UIMenuElement] {
        guard let task = store.task(for: taskID) else { return [] }
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isBlocked = store.hasActiveTimer(inTaskSubtree: taskID)
        let hasNotes = isAddingNotes || UserText.note(editingNotesText ?? task.notes) != nil

        var items: [RowAction] = []
        if hasNotes == false {
            items.append(RowAction(
                title: AppStrings.localized("project.menu.addNotes"),
                symbol: "note.text.badge.plus"
            ) { [weak self] in
                self?.beginAddingNotes()
            })
        }

        items.append(RowAction(
            title: AppStrings.localized("project.menu.addChecklist"),
            symbol: "checklist"
        ) { [weak self] in
            self?.beginAddingChecklist()
        })

        let hasSelectableSubtasks = lines.contains { $0.kind == .task && $0.taskID != nil && !$0.isBlank }
            || (isHidingCompleted && isCompletedExpanded && hiddenCompletedTasks.isEmpty == false)
        items.append(RowAction(
            title: AppStrings.localized("tasks.action.select"),
            symbol: "checkmark.square",
            isEnabled: hasSelectableSubtasks
        ) { [weak self] in
            self?.setMultiSelecting(true)
        })

        let hiding = isHidingCompleted
        items.append(RowAction(
            title: AppStrings.localized(hiding ? "project.menu.showCompleted" : "project.menu.hideCompleted"),
            symbol: hiding ? "eye" : "eye.slash"
        ) { [weak self] in
            self?.toggleHideCompleted()
        })

        if let skip = skipActionState(for: task) {
            items.append(RowAction(
                title: AppStrings.localized(skip.isSkipped ? "project.menu.undoSkip" : "task.attr.repeat.skipThis"),
                symbol: skip.isSkipped ? "arrow.uturn.backward" : "forward.end"
            ) { [weak self] in
                self?.setOccurrenceSkipped(taskID: skip.occurrenceTaskID, isSkipped: skip.isSkipped == false)
            })
        }

        if store.isTaskAvailableForTracking(actionTask) {
            let targetID = actionTask.id
            items.append(RowAction(
                title: AppStrings.addTime,
                symbol: "calendar.badge.plus"
            ) { [weak self] in
                self?.performAfterSettling(on: targetID, savesAll: true) { page, latest in
                    page.context.presentationRouter.presentManualTime(taskID: latest.id, using: page.store)
                }
            })
        }

        items.append(RowAction(
            title: AppStrings.localized("tasks.action.move"),
            symbol: "folder"
        ) { [weak self] in
            self?.performAfterSettling(on: task.id, savesAll: true) { page, latest in
                TaskActions.presentMove(
                    for: [latest],
                    currentCategoryID: page.store.effectiveCategory(for: latest)?.id,
                    in: page.context,
                    presenter: page
                )
            }
        })

        let popToastHost = navigationController ?? self
        let popUndoHost = navigationController?.viewControllers.dropLast().last ?? popToastHost

        items.append(RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false
        ) { [weak self, weak popToastHost, weak popUndoHost] in
            guard let self, let latest = store.task(for: taskID) else { return }
            view.endEditing(true)
            TaskActions.archive([latest], in: context, presenter: popToastHost ?? self, undoHost: popUndoHost)
        })

        items.append(RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false
        ) { [weak self, weak popToastHost, weak popUndoHost] in
            guard let self, let latest = store.task(for: taskID) else { return }
            view.endEditing(true)
            TaskActions.confirmDelete(
                [latest],
                in: context,
                presenter: self,
                toastHost: popToastHost,
                undoHost: popUndoHost
            )
        })

        return RowAction.menu(items)?.children ?? []
    }

    private func beginAddingNotes() {
        view.endEditing(true)
        isAddingNotes = true
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        cell(forRow: Self.headerRowID)?.firstDescendant(ProjectHeaderView.self)?.focusNotes()
    }

    private func beginAddingChecklist() {
        view.endEditing(true)
        showsChecklistSection = true
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        checklistSectionController.addChecklistItem()
    }

    private func toggleHideCompleted() {
        view.endEditing(true)
        _ = saveNow()
        isHidingCompleted.toggle()
        if isHidingCompleted == false { isCompletedExpanded = false }
        adopt()
        reload()
    }

    private func finishTitleEditing() {
        let baseline = titleUndoBaseline
        titleUndoBaseline = nil
        if saveHeaderNow(), let baseline, let current = store.task(for: taskID)?.title, current != baseline {
            registerHeaderTitleUndo(from: current, to: baseline)
        }
        editingTitleText = nil
        reload()
    }

    private func registerHeaderTitleUndo(from current: String, to previous: String) {
        recordUndo { editor in
            guard let page = editor as? ProjectPageViewController else { return }
            page.restoreHeaderTitle(previous, current: current)
        }
    }

    private func restoreHeaderTitle(_ targetTitle: String, current: String) {
        guard let task = store.task(for: taskID) else { return }
        let stored = store.editorDraft(for: task)
        var draft = stored
        draft.title = targetTitle
        guard context.feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        }) != nil else { return }
        registerHeaderTitleUndo(from: targetTitle, to: current)
    }

    private func finishNotesEditing() {
        let baseline = notesUndoBaseline
        notesUndoBaseline = nil
        if saveHeaderNow() {
            let current = store.task(for: taskID)?.notes ?? ""
            if let baseline, UserText.note(current) != UserText.note(baseline) {
                registerHeaderNotesUndo(from: current, to: baseline)
            }
        }
        editingNotesText = nil
        if UserText.note(store.task(for: taskID)?.notes) == nil {
            isAddingNotes = false
        }
        reload()
    }

    private func registerHeaderNotesUndo(from current: String, to previous: String) {
        recordUndo { editor in
            guard let page = editor as? ProjectPageViewController else { return }
            page.restoreHeaderNotes(previous, current: current)
        }
    }

    private func restoreHeaderNotes(_ targetNotes: String, current: String) {
        guard let task = store.task(for: taskID) else { return }
        let stored = store.editorDraft(for: task)
        var draft = stored
        draft.notes = targetNotes
        guard context.feedbackRouter.perform({
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        }) != nil else { return }
        isAddingNotes = UserText.note(targetNotes) != nil
        registerHeaderNotesUndo(from: targetNotes, to: current)
    }

    private func openHeaderSymbolPicker() {
        view.endEditing(true)
        _ = saveHeaderNow()
        guard let task = store.task(for: taskID) else { return }
        let draft = store.editorDraft(for: task)
        let picker = SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) { [weak self] symbol, color in
            self?.applySymbol(iconName: symbol, colorHex: color)
        }
        show(picker, sender: nil)
    }

    private func applySymbol(iconName: String, colorHex: String) {
        guard let task = store.task(for: taskID) else { return }
        let stored = store.editorDraft(for: task)
        var draft = stored
        draft.iconName = iconName
        draft.colorHex = colorHex
        _ = context.feedbackRouter.perform {
            try store.saveTaskDraft(draft, from: stored, selectsSavedTask: false)
        }
    }

    private func applyAttributes(_ nextValues: TaskAttributeValues, toTaskID targetTaskID: UUID) {
        guard let task = store.task(for: targetTaskID) else { return }
        let previous = TaskAttributeValues(draft: store.editorDraft(for: task))
        guard previous != nextValues else { return }
        guard TaskAttributeChipsView.save(values: nextValues, forTaskID: targetTaskID, in: context) else {
            reload()
            return
        }
        let message = Self.attributeUndoMessage(from: previous, to: nextValues)
        UndoToast.show(
            in: self,
            message: message,
            actionName: message
        ) { [context] in
            _ = TaskAttributeChipsView.save(values: previous, forTaskID: targetTaskID, in: context)
        }
    }

    func setOccurrenceSkipped(taskID occurrenceTaskID: UUID, isSkipped: Bool) {
        guard context.feedbackRouter.perform({
            try store.setOccurrenceSkipped(taskID: occurrenceTaskID, isSkipped: isSkipped)
        }) != nil else { return }
        let message = AppStrings.localized(isSkipped ? "project.undo.skipped" : "project.undo.unskipped")
        UndoToast.show(
            in: self,
            message: message,
            actionName: AppStrings.localized(isSkipped ? "task.attr.repeat.skipThis" : "project.menu.undoSkip")
        ) { [context] in
            context.feedbackRouter.perform {
                try context.store.setOccurrenceSkipped(taskID: occurrenceTaskID, isSkipped: isSkipped == false)
            }
        }
    }

    private func skipActionState(for task: TaskNode) -> (occurrenceTaskID: UUID, isSkipped: Bool)? {
        if let summary = store.recurrenceSummary(forTemplateTaskID: task.id),
           summary.isEnabled,
           let latestID = summary.latestOccurrenceTaskID,
           let latestTask = store.task(for: latestID)
        {
            if summary.isLatestOccurrenceSkipped {
                return (latestID, true)
            }
            if latestTask.isCompleted == false {
                return (latestID, false)
            }
            return nil
        }
        if let occurrence = store.taskRecurrenceOccurrences.first(where: { $0.generatedTaskID == task.id }),
           let summary = store.recurrenceSummary(forTemplateTaskID: occurrence.templateTaskID),
           summary.latestOccurrenceTaskID == task.id
        {
            if summary.isLatestOccurrenceSkipped {
                return (task.id, true)
            }
            if task.isCompleted == false {
                return (task.id, false)
            }
        }
        return nil
    }

    static func completedTimestampText(_ date: Date) -> String {
        let now = Date()
        let dayText = TaskAttributeFormatter.shortDayLabel(for: date, now: now)
        let timeText = TimeDisplayFormatter.hourMinute(date, locale: AppStrings.resolvedLocale)
        return String(format: AppStrings.localized("project.completedAtFormat"), dayText, timeText)
    }

    private static func attributeUndoMessage(
        from previous: TaskAttributeValues,
        to next: TaskAttributeValues
    ) -> String {
        let now = Date()
        if previous.startDayKey != next.startDayKey {
            if let text = TaskAttributeFormatter.startDayText(dayKey: next.startDayKey, now: now) { return text }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        if previous.dueAt != next.dueAt {
            if let dueAt = next.dueAt { return TaskAttributeFormatter.dueText(date: dueAt, now: now) }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        if previous.remindAt != next.remindAt {
            if let remindAt = next.remindAt { return TaskAttributeFormatter.remindText(date: remindAt, now: now) }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        if previous.recurrence != next.recurrence {
            if let text = TaskAttributeFormatter.recurrenceText(draft: next.recurrence) { return text }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        if previous.estimatedMinutes != next.estimatedMinutes {
            if let text = TaskAttributeFormatter.estimateText(minutes: next.estimatedMinutes) { return text }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        if previous.quantityGoal != next.quantityGoal {
            if let goal = next.quantityGoal {
                return TaskAttributeFormatter.quantityText(goal: goal)
            }
            return AppStrings.localized("project.undo.clearedAttribute")
        }
        return AppStrings.localized("project.undo.updatedAttribute")
    }
}
