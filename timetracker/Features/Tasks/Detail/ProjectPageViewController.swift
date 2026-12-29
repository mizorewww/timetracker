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
    private lazy var checklistSectionController = ProjectChecklistSection(context: context, session: session, page: self)
    var range = AnalyticsRange.week

    private var showsChecklistSection = false
    private var isAddingNotes = false
    private var isCompletedExpanded = false
    var isTimeAndRecordsExpanded = false
    var isPastOccurrencesExpanded = false

    private var editingTitleText: String?
    private var editingNotesText: String?
    private var titleStep: HeaderTextStep?
    private var notesStep: HeaderTextStep?
    private var pendingHeaderSave: Task<Void, Never>?
    private var pendingChecklistSave: Task<Void, Never>?
    /// Done, with nothing left to do below them.
    private var finishedTasks: [TaskNode] = []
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
    override var documentVerticalInsets: (top: CGFloat?, bottom: CGFloat?)? { (top: 4, bottom: 48) }
    override var pageUndoNoticeName: String? {
        let title = store.task(for: taskID)?.title ?? navigationItem.backButtonTitle ?? ""
        return String(format: AppStrings.localized("undo.page.projectTextFormat"), title)
    }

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
        // Commit in-progress typing/IME text before saving and leaving the page.
        view.endEditing(true)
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
        updateTitle()
    }

    func scrollViewDidScroll(_: UIScrollView) {
        updateTitle()
    }

    /// The bar names the project once the title in the page has scrolled away.
    private func updateTitle() {
        guard isMultiSelecting == false else { return }
        let scrolled = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let shown = scrolled > Theme.minimumTarget ? store.task(for: taskID)?.title : nil
        if title != shown { title = shown }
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
        guard store.task(for: taskID) != nil, store.isTaskDetailRouteValid(taskID) else { return true }
        let title = editingTitleText.map(UserText.singleLine)
        guard title?.isEmpty != true else { return false }
        let notes = editingNotesText.map { UserText.note($0) ?? "" }
        let saved = editTask { draft in
            if let title { draft.title = title }
            if let notes, UserText.note(notes) != UserText.note(draft.notes) {
                draft.notes = notes
            }
        }
        if saved {
            if let title { titleStep?.after.title = title }
            if let notes { notesStep?.after.notes = notes }
        }
        return saved
    }

    /// Changes fields of the page's task and saves them, if any are different.
    @discardableResult
    private func editTask(_ change: (inout TaskEditorDraft) -> Void) -> Bool {
        guard let task = store.task(for: taskID) else { return false }
        let stored = store.editorDraft(for: task)
        var draft = stored
        change(&draft)
        guard draft != stored else { return true }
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
            updateTitle()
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

        if finishedTasks.isEmpty == false {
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
            occurrenceText: occurrenceText(for: task),
            visual: visual,
            attributeValues: TaskAttributeValues(draft: draft),
            attributeContext: TaskAttributeContext(draft: draft, store: store),
            timerKind: timerState.timerKind,
            runningSince: activeSegment?.startedAt,
            notes: notesText,
            showsNotes: showsNotes,
            presenter: self,
            onToggleCompletion: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                TaskActions.toggleCompleted([latest], in: context, presenter: self)
            },
            onTitleBegin: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                titleStep = HeaderTextStep(nameKey: "undo.page.editTitle", before: store.editorDraft(for: latest), page: self)
                editingTitleText = latest.title
            },
            onTitleChange: { [weak self] text in
                guard let self else { return }
                editingTitleText = text
                titleStep?.register()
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
            onToggleSkip: { [weak self] in self?.toggleSkip($0) },
            addActions: addActions(showsNotes: showsNotes),
            onTimerTap: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                context.toggleTimer(for: store.rowActionTarget(for: latest).actionTask.id)
            },
            onStartAlongside: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                context.start(store.rowActionTarget(for: latest).actionTask, alongside: true)
            },
            onNotesBegin: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                notesStep = HeaderTextStep(nameKey: "undo.page.editNotes", before: store.editorDraft(for: latest), page: self)
                editingNotesText = latest.notes ?? ""
            },
            onNotesChange: { [weak self] text in
                guard let self else { return }
                editingNotesText = text
                notesStep?.register()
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
                ViewConfiguration<ProjectHeaderView>(insets: .zero, fillsWidth: true) { view in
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
        let isHiding = isHidingCompleted
        var toggleRow = ListRow.completedToggle(
            id: "project.completed.toggle",
            count: finishedTasks.count,
            isExpanded: isCompletedExpanded
        ) { [weak self] in
            self?.isCompletedExpanded.toggle()
            self?.reload()
        }
        toggleRow.content = toggleRow.content.map { [$0, isHiding] as [AnyHashable] }
        toggleRow.accessories = [hideCompletedButton(isHiding: isHiding)]
        if isHiding == false {
            // They stand in the text above.
            toggleRow.isExpanded = nil
            toggleRow.onSelect = nil
            toggleRow.accessibilityHint = nil
        }

        var rows = [toggleRow]
        if isHiding, isCompletedExpanded {
            rows += finishedTasks.map(completedTaskRow)
        }
        var section = ListSection(id: Self.completedSectionID, rows: rows, appearance: .plain)
        section.verticalInsets = (top: 0, bottom: 20)
        return section
    }

    private func hideCompletedButton(isHiding: Bool) -> UICellAccessory {
        var configuration = UIButton.Configuration.plain()
        configuration.title = AppStrings.localized(isHiding ? "project.completed.show" : "project.completed.hide")
        configuration.contentInsets = .init(top: 12, leading: 12, bottom: 12, trailing: 0)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.toggleHideCompleted()
        })
        button.accessibilityIdentifier = "project.completed.hide"
        return .customView(configuration: .init(customView: button, placement: .trailing()))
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
            finishedTasks = []
            return []
        }

        let hideCompleted = isHidingCompleted
        var finished: [TaskNode] = []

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

        var result: [PageEditorLine] = []

        func appendTask(_ node: TaskNode, parentLineID: UUID?) {
            let isFinished = isTaskDone(node) && hasOpenDescendant(node) == false
            if isFinished { finished.append(node) }
            if isFinished == false || hideCompleted == false {
                result.append(makeEditorLine(for: node, parentLineID: parentLineID))
            }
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

        finishedTasks = finished.sorted { lhs, rhs in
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

    override func canConvertOrRemoveLine(_ line: PageEditorLine) -> Bool {
        guard let id = line.taskID, let task = store.task(for: id) else { return true }
        return store.taskHasEditorProtectedContent(task) == false
    }

    override func toggleCompletion(_ line: PageEditorLine) {
        guard let id = line.taskID, let task = store.task(for: id) else { return }
        TaskActions.toggleCompleted([task], in: context, presenter: self)
    }

    override func openTask(_ line: PageEditorLine) {
        if let id = line.taskID { openSubtask(id) }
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
            onToggleSkip: { [weak self] in self?.toggleSkip($0) }
        )
    }

    override func actions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else { return [] }
        return taskRowMenuActions(for: task, rowID: Self.rowID(for: line.id))
    }

    override func trailingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else {
            return [RowAction(title: AppStrings.delete, symbol: "trash", tint: .systemRed) { [weak self] in
                self?.commit(name: AppStrings.localized("undo.editor.deleteLine")) { $0.removing(lineID: line.id) }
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
            details.append(String(format: AppStrings.localized("page.meta.estimateFormat"), estimate))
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
        _ action: (ProjectPageViewController, TaskNode) -> Void
    ) {
        view.endEditing(true)
        saveNow()
        guard let latest = store.task(for: targetID) else { return }
        action(self, latest)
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
            RowAction(
                title: AppStrings.localized("page.menu.openTask"),
                symbol: "arrow.up.forward.square"
            ) { [weak self] in
                self?.openSubtask(task.id)
            },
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

        if let skip = skipAction(for: task) { items.append(skip) }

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
        performAfterSettling(on: subtaskID) { page, latest in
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
        TaskActions.toggleFavorite(store.rowActionTarget(for: task), in: context, presenter: self)
    }

    private var headerMenuElements: [UIMenuElement] {
        guard let task = store.task(for: taskID) else { return [] }
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isBlocked = store.hasActiveTimer(inTaskSubtree: taskID)
        let hasNotes = isAddingNotes || UserText.note(editingNotesText ?? task.notes) != nil

        var items = addActions(showsNotes: hasNotes)

        let hasSelectableSubtasks = lines.contains { $0.kind == .task && $0.taskID != nil && !$0.isBlank }
            || (isHidingCompleted && isCompletedExpanded && finishedTasks.isEmpty == false)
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

        if let skip = skipAction(for: task) { items.append(skip) }

        if store.isTaskAvailableForTracking(actionTask) {
            let targetID = actionTask.id
            items.append(RowAction(
                title: AppStrings.addTime,
                symbol: "calendar.badge.plus"
            ) { [weak self] in
                self?.performAfterSettling(on: targetID) { page, latest in
                    page.context.presentationRouter.presentManualTime(taskID: latest.id, using: page.store)
                }
            })
        }

        items.append(RowAction(
            title: AppStrings.localized("tasks.action.move"),
            symbol: "folder"
        ) { [weak self] in
            self?.performAfterSettling(on: task.id) { page, latest in
                TaskActions.presentMove(
                    for: [latest],
                    currentCategoryID: page.store.effectiveCategory(for: latest)?.id,
                    in: page.context,
                    presenter: page
                )
            }
        })

        let popToastHost = navigationController ?? self

        items.append(RowAction(
            title: AppStrings.localized("task.action.archive"),
            symbol: "archivebox",
            isEnabled: isBlocked == false
        ) { [weak self, weak popToastHost] in
            guard let self, let latest = store.task(for: taskID) else { return }
            view.endEditing(true)
            TaskActions.archive([latest], in: context, presenter: popToastHost ?? self)
        })

        items.append(RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            isEnabled: isBlocked == false
        ) { [weak self, weak popToastHost] in
            guard let self, let latest = store.task(for: taskID) else { return }
            view.endEditing(true)
            TaskActions.confirmDelete(
                [latest],
                in: context,
                presenter: self,
                toastHost: popToastHost
            )
        })

        return RowAction.menu(items)?.children ?? []
    }

    private func addActions(showsNotes: Bool) -> [RowAction] {
        let notes = RowAction(
            title: AppStrings.localized("project.menu.addNotes"),
            symbol: "note.text.badge.plus"
        ) { [weak self] in
            self?.beginAddingNotes()
        }
        let checklist = RowAction(
            title: AppStrings.localized("project.menu.addChecklist"),
            symbol: "checklist"
        ) { [weak self] in
            self?.beginAddingChecklist()
        }
        return showsNotes ? [checklist] : [notes, checklist]
    }

    private func beginAddingNotes() {
        view.endEditing(true)
        isAddingNotes = true
        UIView.performWithoutAnimation {
            reload()
            updatePropertiesIfNeeded()
            // Only a row on screen can take the caret.
            scrollToRow(Self.headerRowID, animated: false)
            collectionView.layoutIfNeeded()
        }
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
        _ = saveHeaderNow()
        titleStep?.finish()
        titleStep = nil
        editingTitleText = nil
        reload()
    }

    private func finishNotesEditing() {
        _ = saveHeaderNow()
        notesStep?.finish()
        notesStep = nil
        editingNotesText = nil
        if UserText.note(store.task(for: taskID)?.notes) == nil {
            isAddingNotes = false
        }
        reload()
    }

    fileprivate func willUndoHeaderText() {
        // Saves what is still being typed, and frees the field for the old text.
        view.endEditing(true)
    }

    fileprivate func didUndoHeaderText() {
        isAddingNotes = false
        reload()
    }

    private func openHeaderSymbolPicker() {
        view.endEditing(true)
        _ = saveHeaderNow()
        guard let task = store.task(for: taskID) else { return }
        let draft = store.editorDraft(for: task)
        let picker = SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) { [weak self] symbol, color in
            guard let self, let current = store.task(for: taskID) else { return }
            let stored = store.editorDraft(for: current)
            var updated = stored
            updated.iconName = symbol
            updated.colorHex = color
            let name = String(format: AppStrings.localized("undo.task.symbolFormat"), current.title)
            context.saveTask(updated, from: stored, name: name)
        }
        show(picker, sender: nil)
    }

    private func applyAttributes(_ nextValues: TaskAttributeValues, toTaskID targetTaskID: UUID) {
        guard let task = store.task(for: targetTaskID) else { return }
        let previous = TaskAttributeValues(draft: store.editorDraft(for: task))
        guard previous != nextValues else { return }
        let message = Self.attributeUndoMessage(from: previous, to: nextValues)
        let attributeName = AppStrings.localized(Self.changedAttributeNameKey(from: previous, to: nextValues))
        let actionName = String(format: AppStrings.localized("undo.task.attributeFormat"), task.title, attributeName)
        if TaskAttributeChipsView.save(
            values: nextValues,
            forTaskID: targetTaskID,
            in: context,
            name: actionName,
            toastIn: self,
            toastMessage: message
        ) == false {
            reload()
        }
    }

    func skipAction(for task: TaskNode) -> RowAction? {
        store.occurrenceSkip(for: task).map { skip in
            RowAction(title: skip.actionTitle, symbol: skip.actionSymbol) { [weak self] in self?.toggleSkip(skip) }
        }
    }

    private func toggleSkip(_ skip: TaskOccurrenceSkip) {
        guard context.feedbackRouter.perform({
            try store.setOccurrenceSkipped(taskID: skip.taskID, isSkipped: skip.isSkipped == false)
        }) != nil else { return }
        let taskTitle = store.task(for: skip.taskID)?.title ?? store.task(for: taskID)?.title ?? ""
        let actionName = String(
            format: AppStrings.localized(skip.isSkipped ? "undo.task.unskippedFormat" : "undo.task.skippedFormat"),
            taskTitle
        )
        context.registerUndo(
            name: actionName,
            toastIn: self,
            message: AppStrings.localized(skip.isSkipped ? "project.undo.unskipped" : "project.undo.skipped")
        ) {
            try $0.setOccurrenceSkipped(taskID: skip.taskID, isSkipped: skip.isSkipped)
            return true
        }
    }

    static func completedTimestampText(_ date: Date) -> String {
        let now = Date()
        let dayText = TaskAttributeFormatter.shortDayLabel(for: date, now: now)
        let timeText = TimeDisplayFormatter.hourMinute(date, locale: AppStrings.resolvedLocale)
        return String(format: AppStrings.localized("project.completedAtFormat"), dayText, timeText)
    }

    private static func changedAttributeNameKey(
        from previous: TaskAttributeValues,
        to next: TaskAttributeValues
    ) -> String {
        if previous.startDayKey != next.startDayKey { return "task.attr.start" }
        if previous.dueAt != next.dueAt { return "task.attr.due" }
        if previous.remindAt != next.remindAt { return "task.attr.remind" }
        if previous.recurrence != next.recurrence { return "task.attr.repeat" }
        if previous.estimatedMinutes != next.estimatedMinutes { return "task.attr.estimate" }
        return "task.attr.quantity"
    }

    /// A date says by itself which one it is. The other values need the name of the attribute.
    private static func attributeUndoMessage(
        from previous: TaskAttributeValues,
        to next: TaskAttributeValues
    ) -> String {
        func named(_ nameKey: String, _ value: String?) -> String {
            String(
                format: AppStrings.localized("project.undo.attributeFormat"),
                AppStrings.localized(nameKey),
                value ?? AppStrings.localized("project.undo.clearedAttribute")
            )
        }
        if previous.startDayKey != next.startDayKey {
            return TaskAttributeFormatter.startDayText(dayKey: next.startDayKey) ?? named("task.attr.start", nil)
        }
        if previous.dueAt != next.dueAt {
            return next.dueAt.map { TaskAttributeFormatter.dueText(date: $0) } ?? named("task.attr.due", nil)
        }
        if previous.remindAt != next.remindAt {
            return next.remindAt.map { TaskAttributeFormatter.remindText(date: $0) } ?? named("task.attr.remind", nil)
        }
        if previous.recurrence != next.recurrence {
            return named("task.attr.repeat", TaskAttributeFormatter.recurrenceText(draft: next.recurrence))
        }
        if previous.estimatedMinutes != next.estimatedMinutes {
            return named("task.attr.estimate", TaskAttributeFormatter.estimateText(minutes: next.estimatedMinutes))
        }
        return named("task.attr.quantity", next.quantityGoal.map { TaskAttributeFormatter.quantityText(goal: $0) })
    }
}

/// Typing in the title or the notes. It is one step from the first change on, so
/// that Cmd+Z takes it back with the caret still there, and it outlives the page.
@MainActor
private final class HeaderTextStep {
    private let nameKey: String
    private let before: TaskEditorDraft
    /// `before` with the text as it was last saved.
    var after: TaskEditorDraft
    private let context: SceneContext
    private weak var page: ProjectPageViewController?
    private var isRegistered = false

    init(nameKey: String, before: TaskEditorDraft, page: ProjectPageViewController) {
        self.nameKey = nameKey
        self.before = before
        after = before
        context = page.context
        self.page = page
    }

    func register() {
        guard isRegistered == false else { return }
        isRegistered = true
        context.undoManager?.record(
            name: AppStrings.localized(nameKey), owner: self, notifies: false, retainOwner: true
        ) { [weak self] in self?.undo() ?? .failed }
    }

    /// Text that is as it was before leaves no step behind.
    func finish() {
        guard after.hasChanges(from: before) == false else { return }
        context.undoManager?.removeAllActions(withTarget: self)
    }

    private func undo() -> UndoStepOutcome {
        let isOffScreen = page?.isVisibleOnScreen != true
        page?.willUndoHeaderText()
        guard context.feedbackRouter.perform({
            try context.store.saveTaskDraft(before, from: after, selectsSavedTask: false)
        }) != nil else { return .failed }
        page?.didUndoHeaderText()
        if isOffScreen {
            context.undoManager?.postNotice(
                actionName: String(format: AppStrings.localized("undo.page.projectTextFormat"), before.title), isRedo: false
            )
        }
        return .undone
    }
}
