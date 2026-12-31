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
    /// Apart, the star and the menu are two targets and not one.
    private static let barItemSpacing: CGFloat = 16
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
    /// Decided when the page opens, so that the first tick moves nothing that is below.
    private var showsCompletedSection: Bool?
    var isTimeAndRecordsExpanded = false
    var isPastOccurrencesExpanded = false

    /// What was typed and is not saved yet.
    private var editingTitleText: String?
    private var editingNotesText: String?
    /// The task before the title or the notes were typed in, which is one step once the editing ends.
    private var draftBeforeTitle: TaskEditorDraft?
    private var draftBeforeNotes: TaskEditorDraft?
    private var plannedLines: [UUID: [PageLine]] = [:]
    private lazy var planActions = TimelinePlanActions(context: context, page: self, offersOpenTask: false)
    /// Done, with nothing left to do below them.
    private var finishedTasks: [TaskNode] = []
    private var finishedPlaces = FinishedPlaces()
    /// What each task had when its chips were first shown here.
    private var attributesWhenOpened: [UUID: TaskAttributeValues] = [:]
    private struct HeaderRowKey: Hashable {
        let taskID: UUID
        let title: String
        let isCompleted: Bool
        let visual: TaskVisualPresentation
        let timerKind: TaskTimerActionKind?
        let runningSince: Date?
        let notes: String
        let showsNotes: Bool
        let details: String?
        let plan: String?
        let parentTitle: String?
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
    override var showsChipsForEditingTask: Bool { true }
    override var documentVerticalInsets: (top: CGFloat?, bottom: CGFloat?)? { (top: 4, bottom: 48) }
    override var page: PageTarget { .project(taskID) }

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
        checklistSectionController.onCommit = { [weak self] in self?.saveTask() }
        checklistSectionController.onTyping = { [weak self] in self?.saveTypingSoon() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.selfSizingInvalidation = .enabled
        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .systemBackground
        collectionView.accessibilityIdentifier = "task.detail"
        favoriteItem.accessibilityIdentifier = "project.nav.favorite"
        navigationItem.rightBarButtonItems = [moreItem, .fixedSpace(Self.barItemSpacing), favoriteItem, selectItem]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        context.presentationRouter.registerOpenTaskDetailSave(id: registrationID, taskID: taskID) { [weak self] in
            self?.settle() ?? true
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if settle() {
            finishedPlaces.settle()
            session.finishedPlaces.settle()
            showsCompletedSection = nil
            adopt()
            reload()
        }
        let stack = navigationController?.viewControllers ?? []
        if stack.contains(self) == false || stack.last === self {
            context.presentationRouter.unregisterOpenTaskDetailSave(id: registrationID)
        }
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
        selectItem.isHidden = hasSelectableSubtasks == false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        cell(forRow: Self.headerRowID)?.firstDescendant(ProjectHeaderView.self)?.writePending()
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

    // MARK: - Saving

    /// Saves the task as well as the text below it.
    @discardableResult
    override func settle() -> Bool {
        let isTaskSaved = saveTask()
        return super.settle() && isTaskSaved
    }

    /// Saves the title, the notes and the checklist.
    @discardableResult
    private func saveTask() -> Bool {
        guard store.isTaskDetailRouteValid(taskID) else { return true }
        var title = editingTitleText.map(UserText.singleLine)
        // A name that was deleted altogether is again what it was, also where a part of it was saved.
        if title?.isEmpty == true { title = draftBeforeTitle?.title ?? session.stored.title }
        let notes = editingNotesText.map { UserText.note($0) ?? "" }
        if let title { session.draft.title = title }
        if let notes, UserText.note(notes) != UserText.note(session.draft.notes) { session.draft.notes = notes }
        if session.hasUnsavedChanges {
            guard session.isValid else { return false }
            let saved = context.feedbackRouter.perform { try session.save(selectsSavedTask: false) } != nil
            reload()
            guard saved else {
                // Text that could not be saved must not come back with a later edit.
                session.draft.title = session.stored.title
                session.draft.notes = session.stored.notes
                return false
            }
        }
        // From here on a field shows what is stored, which undo may change. A space at the end stays until then.
        if editingTitleText == session.stored.title { editingTitleText = nil }
        if editingNotesText == session.stored.notes { editingNotesText = nil }
        return true
    }

    override func didChangeMultiSelecting(_ isMultiSelecting: Bool) {
        if isMultiSelecting {
            navigationItem.hidesBackButton = true
            navigationItem.rightBarButtonItems = [multiSelectToolbar.doneItem]
            toolbarItems = multiSelectToolbar.items
        } else {
            updateTitle()
            bottomBar = nil
            navigationItem.hidesBackButton = false
            navigationItem.rightBarButtonItems = [moreItem, .fixedSpace(Self.barItemSpacing), favoriteItem, selectItem]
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
        plannedLines = store.plannedLines(from: Calendar.current.startOfDay(for: clock.now))
        let isLive = store.hasActiveTimer(inTaskSubtree: taskID)
        clock.refresh(isLive: isLive, showsSeconds: isLive && store.liveWorkedSeconds(for: taskID, at: clock.now) < 60)
        let workedSeconds = store.liveWorkedSeconds(for: taskID, at: clock.now)

        var sections: [ListSection] = [
            headerSection(for: task),
            documentSection(),
        ]

        let showsCompleted = showsCompletedSection ?? (finishedTasks.isEmpty == false)
        showsCompletedSection = showsCompleted
        if showsCompleted, finishedTasks.isEmpty == false { sections.append(completedSection()) }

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
        let quantitySections = quantitySections
        let hasRecords = isLive || workedSeconds > 0 || quantitySections.isEmpty == false || isTrackedInHeatmap
        if hasRecords {
            lowerSections.append(timeAndRecordsToggleSection(workedSeconds: workedSeconds, isLive: isLive))
        }
        if hasRecords, isTimeAndRecordsExpanded {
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
        let timerKind = store.timerButtonKind(for: actionTask)
        let titleText = editingTitleText ?? task.title
        let notesText = editingNotesText ?? (task.notes ?? "")
        let showsNotes = isAddingNotes || UserText.note(notesText) != nil

        let attributes = attributeValues(of: task)
        let details = occurrenceText(for: actionTask)
        let plan = plannedText(for: task)

        // A day of a repeating task is in the place of that task.
        let parent = store.task(for: store.repeatingTaskID(for: taskID))?.parentID.flatMap(store.task)

        let content = ProjectHeaderView.Content(
            taskID: task.id,
            title: titleText,
            parentTitle: parent?.title,
            isCompleted: actionTask.isCompleted,
            canComplete: store.isSkipped(actionTask) == false,
            details: details,
            plan: plan,
            planActions: planEditActions(for: task),
            visual: visual,
            attributeValues: attributes,
            attributeContext: TaskAttributeContext(draft: draft, store: store),
            attributesWhenOpened: attributesWhenOpened(of: task.id, now: attributes),
            timerKind: timerKind,
            timerNote: timerKind == nil ? timerNote(for: task, actionTask: actionTask) : nil,
            runningSince: activeSegment?.startedAt,
            notes: notesText,
            showsNotes: showsNotes,
            presenter: self,
            onToggleCompletion: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                TaskActions.toggleCompleted([latest], in: context)
            },
            onTitleChange: { [weak self] text in
                guard let self else { return }
                if draftBeforeTitle == nil { draftBeforeTitle = session.stored }
                editingTitleText = text
                saveTypingSoon()
            },
            onTitleReturn: { [weak self] in
                guard let self else { return }
                finishTitleEditing()
                focusFirstBodyLine()
            },
            onTitleEnd: { [weak self] in
                self?.finishTitleEditing()
            },
            onOpenParent: { [weak self] in
                if let parent { self?.openSubtask(parent.id) }
            },
            onSymbolTap: { [weak self] in
                self?.openHeaderSymbolPicker()
            },
            onAttributesChange: { [weak self] nextValues in
                self?.applyAttributes(nextValues, toTaskID: task.id) ?? false
            },
            onToggleSkip: { [context] in context.setSkipped($0) },
            addActions: addActions(to: task, showsNotes: showsNotes),
            onTimerTap: { [weak self] in
                guard let self, let latest = store.task(for: taskID) else { return }
                context.toggleTimer(for: store.rowActionTarget(for: latest).actionTask.id)
            },
            onNotesChange: { [weak self] text in
                guard let self else { return }
                if draftBeforeNotes == nil { draftBeforeNotes = session.stored }
                editingNotesText = text
                saveTypingSoon()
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
                timerKind: timerKind,
                runningSince: activeSegment?.startedAt,
                notes: notesText,
                showsNotes: showsNotes,
                details: details,
                plan: plan,
                parentTitle: parent?.title,
                revision: store.taskReadModelRevision
            ),
            configuration: { state in
                ViewConfiguration<ProjectHeaderView>(insets: .zero, fillsWidth: true) { view in
                    view.configure(content, isSelecting: state.isEditing)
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
            toggleRow.onSelect = { [weak self] in self?.toggleHideCompleted() }
            toggleRow.accessibilityHint = AppStrings.localized("project.menu.hideCompleted")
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
        configuration.contentInsets = .init(top: 13, leading: 16, bottom: 13, trailing: 0)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.toggleHideCompleted()
        })
        button.accessibilityLabel = AppStrings.localized(isHiding ? "project.menu.showCompleted" : "project.menu.hideCompleted")
        button.accessibilityIdentifier = "project.completed.hide"
        return .customView(configuration: .init(customView: button, placement: .trailing()))
    }

    private func completedTaskRow(_ task: TaskNode) -> ListRow {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        // The list is flat, so a task from further below names the one it belongs to.
        let parentTitle = task.parentID == taskID ? nil : task.parentID.flatMap(store.task)?.title
        let completedText = [actionTask.completedAt.map { Self.completedTimestampText($0) }, parentTitle].compactMap(\.self).joined(separator: " · ")
        let content = TaskLineRowView.Content(
            taskID: task.id,
            title: task.title,
            isCompleted: true,
            colorHex: task.colorHex ?? ChecklistVisualSanitizer.defaultColor,
            detail: completedText
        )
        let rowID = "\(Self.completedRowPrefix)\(task.id.uuidString)"
        let menu = taskRowMenuActions(for: task, rowID: rowID)
        let trailing = taskRowTrailingSwipeActions(for: task)

        var row = ListRow(
            id: rowID,
            content: [AnyHashable(content), menu.map(\.title)],
            configuration: { [weak self] state in
                ViewConfiguration<TaskLineRowView>(
                    insets: .init(top: 0, leading: 16, bottom: 0, trailing: 12), leadingOutset: CompletionButton.leadingInset
                ) { view in
                    view.configure(content, isSelecting: state.isEditing)
                    view.onToggle = {
                        guard let self, let latest = self.store.task(for: task.id) else { return }
                        TaskActions.toggleCompleted([latest], in: self.context)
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

    private var isTrackedInHeatmap: Bool {
        store.todayHeatmapOwnerTaskID(for: taskID).map(store.todayHeatmapSelectedTaskIDs.contains) ?? false
    }

    private func setTrackedInHeatmap(_ isOn: Bool) {
        let previousIDs = store.todayHeatmapSelectedTaskIDs
        if context.feedbackRouter.perform({ try store.setTodayHeatmapTrackingEnabled(isOn, for: taskID) }) == true {
            let key = isOn ? "undo.task.heatmapShownFormat" : "undo.task.heatmapHiddenFormat"
            // Without a banner, which would cover the switch.
            context.registerUndo(name: String(format: AppStrings.localized(key), store.task(for: taskID)?.title ?? "")) {
                try $0.setTodayHeatmapTaskIDs(previousIDs)
                return true
            }
        }
        reload()
    }

    private func heatmapSection(for task: TaskNode) -> ListSection {
        let ownerID = store.todayHeatmapOwnerTaskID(for: taskID)
        let selected = store.todayHeatmapSelectedTaskIDs
        let isTracking = isTrackedInHeatmap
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
        ) { [weak self] in self?.setTrackedInHeatmap($0) }]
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
        let reason: String? = if isAvailable == false {
            "unavailable"
        } else {
            isLimitReached ? "limitReached" : nil
        }
        return ListSection(
            id: "heatmap",
            header: AppStrings.localized("task.detail.heatmap.title"),
            footer: reason.map { AppStrings.localized("task.detail.heatmap.\($0)") },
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
        var finished: [(node: TaskNode, completedAt: Date)] = []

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

        // Whether the task is in the text, and with it the one above it.
        @discardableResult
        func appendTask(_ node: TaskNode, parentLineID: UUID?) -> Bool {
            var completedAt = hasOpenDescendant(node) ? nil : store.rowActionTarget(for: node).actionTask.completedAt
            if hideCompleted { completedAt = finishedPlaces.completedAt(node.id, now: completedAt) }
            let index = result.count
            result.append(makeEditorLine(for: node, parentLineID: parentLineID, hasOpenSubtask: hasOpenDescendant(node)))
            let shownChildren = directSubtasks(of: node).count { appendTask($0, parentLineID: node.id) }
            if hideCompleted, shownChildren > 0 { completedAt = nil }
            if let completedAt { finished.append((node, completedAt)) }
            result[index].isHidden = completedAt != nil && hideCompleted
            return result[index].isHidden == false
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
            if lhs.completedAt != rhs.completedAt { return lhs.completedAt > rhs.completedAt }
            return lhs.node.id < rhs.node.id
        }.map(\.node)
        return result
    }

    override func canConvertOrRemoveLine(_ line: PageEditorLine) -> Bool {
        guard let id = line.taskID, let task = store.task(for: id) else { return true }
        return store.taskHasEditorProtectedContent(task) == false
    }

    override func toggleCompletion(_ line: PageEditorLine) {
        guard let id = line.taskID, let task = store.task(for: id) else { return }
        TaskActions.toggleCompleted([task], in: context)
    }

    override func openTask(_ line: PageEditorLine) {
        if let id = line.taskID { openSubtask(id) }
    }

    override func chips(for line: PageEditorLine) -> PageLineChips? {
        guard line.kind == .task else { return nil }
        // They stand below a new task before it is saved. Coming with the save, they would move what is below.
        let id = line.taskID ?? line.id
        let task = store.task(for: id)
        let draft = task.map(store.editorDraft) ?? TaskEditorDraft(parentID: nil)
        let values = TaskAttributeValues(draft: draft)
        return .attributes(PageLineAttributeChips(
            taskID: id,
            isEnabled: task != nil,
            values: values,
            context: TaskAttributeContext(draft: draft, store: store),
            valuesWhenOpened: task == nil ? values : attributesWhenOpened(of: id, now: values),
            presenter: self,
            onChange: { [weak self] nextValues in
                self?.applyAttributes(nextValues, toTaskID: id) ?? false
            },
            onToggleSkip: { [context] in context.setSkipped($0) },
            onOpen: { [weak self] in self?.openSubtask(id) }
        ))
    }

    override func actions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else { return [] }
        return taskRowMenuActions(for: task, rowID: Self.rowID(for: line.id))
    }

    override func leadingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else { return [] }
        let actions = taskActions(for: task)
        return [actions.favorite, actions.addTime, skipAction(for: task)].compactMap(\.self)
    }

    override func trailingSwipeActions(for line: PageEditorLine) -> [RowAction] {
        guard line.kind == .task, let id = line.taskID, let task = store.task(for: id) else { return [] }
        return taskRowTrailingSwipeActions(for: task)
    }

    // MARK: - Subtask Line Construction & Actions

    private func makeEditorLine(for task: TaskNode, parentLineID: UUID?, hasOpenSubtask: Bool) -> PageEditorLine {
        let target = store.rowActionTarget(for: task)
        let actionTask = target.actionTask
        let isCompleted = actionTask.isCompleted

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
                canComplete: store.isSkipped(actionTask) == false,
                colorHex: task.colorHex,
                // Why it stays, and is not counted, while completed tasks are hidden.
                details: (isCompleted && hasOpenSubtask ? [AppStrings.localized("page.meta.openSubtasks")] : [])
                    + attributeDetails(for: task, actionTask: actionTask),
                reason: nil,
                timerKind: store.timerButtonKind(for: actionTask),
                runningSince: store.activeSegment(for: actionTask.id)?.startedAt,
                isNext: false
            )
        )
    }

    private func plannedText(for task: TaskNode) -> String? {
        TaskAttributeFormatter.plannedText(starts: plans(of: task).compactMap(\.startsAt), now: clock.now)
    }

    private func plans(of task: TaskNode) -> [PageLine] {
        plannedLines[store.repeatingTaskID(for: task.id)] ?? []
    }

    private func planEditActions(for task: TaskNode) -> [RowAction] {
        plans(of: task).compactMap { line in
            guard let startsAt = line.startsAt,
                  let text = TaskAttributeFormatter.plannedText(starts: [startsAt], now: clock.now)
            else { return nil }
            return RowAction(title: text, symbol: "calendar") { [weak self] in
                self?.performAfterSettling(on: task.id) { page, _ in
                    page.planActions.editPlan(lineID: line.id, displayedDay: startsAt)
                }
            }
        }
    }

    private func attributeDetails(for task: TaskNode, actionTask: TaskNode) -> [String] {
        let now = clock.now
        var details = [TaskAttributeFormatter.otherDayRunningText(of: actionTask, in: store)].compactMap(\.self)
        if let start = TaskAttributeFormatter.startDayText(dayKey: task.startDayKey, now: now) {
            details.append(start)
        }
        if let dueAt = store.dueDate(of: actionTask) {
            details.append(TaskAttributeFormatter.dueText(date: dueAt, now: now))
        }
        if let planned = plannedText(for: task) { details.append(planned) }
        if let remindAt = store.reminderDate(of: task, now: now) {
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
        if let quantity = TaskAttributeFormatter.quantityText(of: [actionTask, task], in: store) { details.append(quantity) }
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
        settle()
        guard let latest = store.task(for: targetID) else { return }
        action(self, latest)
    }

    /// Every command saves what is being typed first.
    private func taskActions(for task: TaskNode) -> TaskActions {
        TaskActions(task: task, context: context, presenter: self) { [weak self] in
            self?.view.endEditing(true)
            self?.settle()
        }
    }

    private func taskRowTrailingSwipeActions(for task: TaskNode) -> [RowAction] {
        let actions = taskActions(for: task)
        return [actions.delete, actions.archive, actions.move].filter(\.isEnabled)
    }

    private func taskRowMenuActions(for task: TaskNode, rowID: String) -> [RowAction] {
        let open = RowAction(
            title: AppStrings.localized("page.menu.openTask"),
            symbol: "arrow.up.forward.square"
        ) { [weak self] in
            self?.openSubtask(task.id)
        }
        let select = RowAction(
            title: AppStrings.localized("tasks.action.select"),
            symbol: "checkmark.square"
        ) { [weak self] in
            self?.setMultiSelecting(true, initialRowID: rowID)
        }
        return [open] + taskActions(for: task).menu + [skipAction(for: task), select].compactMap(\.self)
    }

    func openSubtask(_ subtaskID: UUID) {
        performAfterSettling(on: subtaskID) { page, latest in
            page.store.openTaskDetail(latest.id, in: page.returnDestination, fromTask: page.taskID)
        }
    }

    // MARK: - Header Actions, Nav Bar & Undo

    private var hasSelectableSubtasks: Bool {
        lines.contains { $0.kind == .task && $0.taskID != nil && !$0.isBlank }
            || (isHidingCompleted && isCompletedExpanded && finishedTasks.isEmpty == false)
    }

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
        TaskActions.toggleFavorite(store.rowActionTarget(for: task), in: context)
    }

    private var headerMenuElements: [UIMenuElement] {
        guard let task = store.task(for: taskID) else { return [] }
        let hasNotes = isAddingNotes || UserText.note(editingNotesText ?? task.notes) != nil

        var items = addActions(to: task, showsNotes: hasNotes)

        if finishedTasks.isEmpty == false {
            let hiding = isHidingCompleted
            items.append(RowAction(
                title: AppStrings.localized(hiding ? "project.menu.showCompleted" : "project.menu.hideCompleted"),
                symbol: hiding ? "eye" : "eye.slash"
            ) { [weak self] in
                self?.toggleHideCompleted()
            })
        }

        if let skip = skipAction(for: task) { items.append(skip) }

        let actions = taskActions(for: task)
        items += [actions.addTime, actions.move, actions.archive, actions.delete].compactMap(\.self)

        return RowAction.menu(items)?.children ?? []
    }

    private func addActions(to task: TaskNode, showsNotes: Bool) -> [RowAction] {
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
        let subtask = RowAction(title: AppStrings.localized("project.menu.addSubtask"), symbol: "circle.badge.plus") { [weak self] in
            self?.beginLastTask()
        }
        var actions = (showsNotes ? [] : [notes]) + [subtask, checklist]
        let target = store.rowActionTarget(for: task).actionTask
        if target.isCompleted == false {
            actions.append(RowAction(
                title: AppStrings.localized("timeline.editor.scheduleInboxTitle"), symbol: "calendar.badge.clock"
            ) { [weak self] in
                self?.performAfterSettling(on: target.id) { $0.planActions.planTask($1.id) }
            })
        }
        return actions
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
        settle()
        isHidingCompleted.toggle()
        finishedPlaces.settle()
        showsCompletedSection = nil
        if isHidingCompleted == false { isCompletedExpanded = false }
        adopt()
        reload()
    }

    private func finishTitleEditing() {
        let isEmptied = editingTitleText.map { UserText.singleLine($0).isEmpty } == true
        saveTask()
        editingTitleText = nil
        if isEmptied { context.undoManager?.showNotRenamed(session.stored.title) }
        if let before = draftBeforeTitle {
            draftBeforeTitle = nil
            var after = before
            after.title = session.stored.title
            context.recordTaskSaveUndo(
                from: before, to: after,
                name: String(format: AppStrings.localized("undo.checklist.renamedFormat"), after.title)
            )
        }
        reload()
    }

    private func finishNotesEditing() {
        saveTask()
        editingNotesText = nil
        isAddingNotes = false
        if let before = draftBeforeNotes {
            draftBeforeNotes = nil
            var after = before
            after.notes = session.stored.notes
            context.recordTaskSaveUndo(
                from: before, to: after,
                name: String(
                    format: AppStrings.localized("undo.task.attributeFormat"),
                    after.title, AppStrings.localized("editor.task.notes")
                )
            )
        }
        reload()
    }

    private func openHeaderSymbolPicker() {
        view.endEditing(true)
        guard let task = store.task(for: taskID) else { return }
        let draft = store.editorDraft(for: task)
        let visual = TaskVisualPresentation(iconName: draft.iconName, colorHex: draft.colorHex)
        let picker = SymbolPickerViewController(symbolName: visual.symbolName, colorHex: visual.colorHex) { [weak self] symbol, color in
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

    private func attributesWhenOpened(of taskID: UUID, now: TaskAttributeValues) -> TaskAttributeValues {
        if attributesWhenOpened[taskID] == nil { attributesWhenOpened[taskID] = now }
        return attributesWhenOpened[taskID] ?? now
    }

    /// The page of a day shows the rule of the task that repeats.
    /// The dates and the rule of a repeating task stand on the page of each of its days, and are changed there.
    private func attributeValues(of task: TaskNode) -> TaskAttributeValues {
        var values = TaskAttributeValues(draft: store.editorDraft(for: task))
        if let repeatingTask = store.task(for: store.repeatingTaskID(for: task.id)) {
            values.startDayKey = values.startDayKey ?? repeatingTask.startDayKey
            values.recurrence = store.editorDraft(for: repeatingTask).recurrence
        }
        values.dueAt = store.dueDate(of: task)
        values.remindAt = store.reminderDate(of: task)
        return values
    }

    /// Why the task cannot be started today.
    private func timerNote(for task: TaskNode, actionTask: TaskNode) -> String? {
        guard task.isArchivedForLifecycle == false, actionTask.isCompleted == false, store.isTaskRecurrenceTemplate(task) else { return nil }
        // That the day was skipped stands above already.
        let reason = store.isSkipped(actionTask) ? nil : AppStrings.localized(TaskTrackingObstacle.futureDay.rawValue)
        let draft = store.editorDraft(for: task)
        let next = draft.recurrence.flatMap {
            TaskAttributeFormatter.nextOccurrenceLine(
                for: $0, settledDayKey: TaskAttributeContext(draft: draft, store: store).settledDayKey, now: clock.now
            )
        }
        return [reason, next].compactMap(\.self).joined(separator: "\n")
    }

    private func applyAttributes(_ nextValues: TaskAttributeValues, toTaskID shownTaskID: UUID) -> Bool {
        guard var task = store.task(for: shownTaskID) else { return false }
        let shown = attributeValues(of: task)
        guard shown != nextValues else { return true }
        let change = Self.attributeChange(from: shown, to: nextValues)
        let isOfDay = shown.estimatedMinutes != nextValues.estimatedMinutes || shown.quantityGoal != nextValues.quantityGoal
            || (shown.dueAt != nextValues.dueAt && task.dueAt != nil) || (shown.remindAt != nextValues.remindAt && task.remindAt != nil)
        if isOfDay == false, let repeatingTask = store.task(for: store.repeatingTaskID(for: shownTaskID)) { task = repeatingTask }
        var values = TaskAttributeValues(draft: store.editorDraft(for: task))
        func take(_ field: WritableKeyPath<TaskAttributeValues, some Equatable>) {
            if shown[keyPath: field] != nextValues[keyPath: field] { values[keyPath: field] = nextValues[keyPath: field] }
        }
        take(\.startDayKey); take(\.dueAt); take(\.remindAt); take(\.recurrence); take(\.estimatedMinutes); take(\.quantityGoal)
        if shown.activeRecurrence != nil, values.activeRecurrence == nil {
            // It goes on with the dates of the day it was on.
            (values.dueAt, values.remindAt) = (shown.dueAt, shown.remindAt)
        }
        let message = String(format: AppStrings.localized("project.undo.taskFormat"), task.title, change.message)
        let actionName = String(format: AppStrings.localized("undo.task.attributeFormat"), task.title, change.name)
        guard TaskAttributeChipsView.save(
            values: values,
            forTaskID: task.id,
            in: context,
            name: actionName,
            toastMessage: message
        ) else { return false }
        if store.isTaskDetailRouteValid(shownTaskID) == false {
            // Without a rule the day goes on as the task itself.
            store.openTaskDetail(task.id, in: returnDestination, fromTask: store.openTaskPaths[returnDestination]?.last)
        }
        return true
    }

    func skipAction(for task: TaskNode) -> RowAction? {
        store.occurrenceSkip(for: task).map(context.skipAction)
    }

    static func completedTimestampText(_ date: Date) -> String {
        let now = Date()
        let dayText = TaskAttributeFormatter.shortDayLabel(for: date, now: now)
        let timeText = TimeDisplayFormatter.hourMinute(date)
        return String(format: AppStrings.localized("project.completedAtFormat"), dayText, timeText)
    }

    /// The name of the changed attribute, and what it says now. A date says by itself
    /// which one it is; the other values need the name.
    private static func attributeChange(
        from previous: TaskAttributeValues,
        to next: TaskAttributeValues
    ) -> (name: String, message: String) {
        func change(_ nameKey: String, _ value: String?, isDate: Bool = false) -> (name: String, message: String) {
            let name = AppStrings.localized(nameKey)
            if isDate, let value { return (name, value) }
            return (name, String(
                format: AppStrings.localized("project.undo.attributeFormat"),
                name, value ?? AppStrings.localized("project.undo.clearedAttribute")
            ))
        }
        if previous.startDayKey != next.startDayKey {
            return change("task.attr.start", TaskAttributeFormatter.startDayText(dayKey: next.startDayKey), isDate: true)
        }
        if previous.dueAt != next.dueAt {
            return change("task.attr.due", next.dueAt.map { TaskAttributeFormatter.dueText(date: $0) }, isDate: true)
        }
        if previous.remindAt != next.remindAt {
            return change("task.attr.remind", next.remindAt.map { TaskAttributeFormatter.reminderText(date: $0) }, isDate: true)
        }
        if previous.recurrence != next.recurrence {
            return change("task.attr.repeat", TaskAttributeFormatter.recurrenceText(draft: next.recurrence))
        }
        if previous.estimatedMinutes != next.estimatedMinutes {
            return change("task.attr.estimate", TaskAttributeFormatter.estimateText(minutes: next.estimatedMinutes))
        }
        return change("task.attr.quantity", next.quantityGoal.map { TaskAttributeFormatter.quantityText(goal: $0) })
    }
}
