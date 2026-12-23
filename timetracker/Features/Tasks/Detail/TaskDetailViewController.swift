import UIKit

/// A task's page: its editable fields, saved as they change, and what was
/// tracked for it.
final class TaskDetailViewController: ListViewController {
    let context: SceneContext
    let taskID: UUID
    private let returnDestination: TimeTrackerStore.DesktopDestination
    private let shell: RootLayoutPolicy.Shell
    let session: TaskEditorSession
    private let autosave: TaskDetailAutosaveController
    private var autosaveRequest: TaskDetailAutosaveRequest?
    private var shownStatus = TaskDetailAutosaveController.Status.idle
    private let registrationID = UUID()
    private lazy var form = TaskForm(context: context, session: session, page: self)
    private(set) lazy var clock = PageClock { [weak self] in self?.reload() }
    var range = AnalyticsRange.week

    private lazy var addTimeItem = UIBarButtonItem(
        image: UIImage(systemName: "calendar.badge.plus"),
        primaryAction: UIAction(image: UIImage(systemName: "calendar.badge.plus")) { [context, taskID] _ in
            context.presentationRouter.presentManualTime(taskID: taskID, using: context.store)
        }
    )

    var store: TimeTrackerStore {
        context.store
    }

    init(
        context: SceneContext,
        task: TaskNode,
        returnDestination: TimeTrackerStore.DesktopDestination,
        shell: RootLayoutPolicy.Shell
    ) {
        self.context = context
        taskID = task.id
        self.returnDestination = returnDestination
        self.shell = shell
        session = TaskEditorSession(store: context.store, initialDraft: context.store.editorDraft(for: task))
        autosave = .workspaceController(store: context.store, session: session)
        super.init()
        navigationItem.largeTitleDisplayMode = .never
        form.onCommit = { [weak self] in self?.commitField() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "task.detail"
        addTimeItem.accessibilityLabel = AppStrings.addTime
        addTimeItem.accessibilityIdentifier = "task.detail.addTime"
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            // Built when the menu opens, so it offers what the task allows then.
            UIDeferredMenuElement.uncached { [weak self] in $0(self?.menuElements ?? []) },
        ]))
        more.accessibilityLabel = AppStrings.localized("common.more")
        more.accessibilityIdentifier = "task.detail.more"
        navigationItem.rightBarButtonItems = [more, addTimeItem]
    }

    private var menuElements: [UIMenuElement] {
        guard let task = store.task(for: taskID) else { return [] }
        let actions = TaskActions(
            task: task, context: context, preservingDestination: returnDestination, showsBlockedArchive: true
        )
        return RowAction.menu(actions.menu)?.children ?? []
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
        context.presentationRouter.registerOpenTaskDetailSave(id: registrationID, taskID: taskID) { [weak self] in
            self?.saveNow() ?? true
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
        let isSaved = saveNow()
        // Below a symbol picker the page is still in use.
        let stack = navigationController?.viewControllers ?? []
        if stack.contains(self) == false || stack.last === self {
            context.presentationRouter.unregisterOpenTaskDetailSave(id: registrationID)
        }
        // An edit that cannot be saved is reported instead of vanishing. A
        // covered page reports now, because it is not told when it goes.
        guard isSaved == false, let message = autosave.unsavedChangesMessage else { return }
        presentUnsavedChanges(message)
    }

    private func presentUnsavedChanges(_ message: String) {
        context.feedbackRouter.present(title: AppStrings.localized("task.autosave.failed"), message: message)
    }

    override func updateProperties() {
        synchronizeSession()
        super.updateProperties()
        let status = autosave.status
        defer { shownStatus = status }
        // Another edit made below the question does not ask it again.
        if status == .conflicted, shownStatus != .conflicted, session.pendingReloadDraft == nil { askAboutStaleDraft() }
    }

    // MARK: - Saving

    private func synchronizeSession() {
        guard let task = store.task(for: taskID) else { return }
        title = task.title
        addTimeItem.isHidden = store.isTaskAvailableForTracking(task) == false
        session.synchronizeWithStoreIfClean(
            taskID: taskID,
            sourceBaseline: store.editorDraft(for: task).baseline,
            parentCandidateIDs: store.validParentTasks(for: taskID).map(\.id),
            isEditing: isEditingText
        )
        let request = TaskDetailAutosaveRequest(
            isEnabled: store.isTaskDetailRouteValid(taskID),
            draft: session.draft,
            hasUnsavedChanges: session.hasUnsavedChanges,
            isValid: session.isPersistenceValid
        )
        guard request != autosaveRequest else { return }
        autosaveRequest = request
        autosave.update(with: request)
    }

    func commitField() {
        let knownMessage = autosave.unsavedChangesMessage
        // Below a symbol picker the page does not follow the store by itself. In
        // sight it does, but not while the caret moves from one field to the next.
        if view.window == nil { synchronizeSession() }
        autosave.flush(session: session, isEnabled: store.isTaskDetailRouteValid(taskID))
        // It may also never be seen again.
        if view.window == nil, let message = autosave.unsavedChangesMessage, message != knownMessage {
            presentUnsavedChanges(message)
        }
        // Takes over what changed elsewhere while the field was edited.
        reload()
    }

    /// Saves every pending edit; false when one could not be saved.
    @discardableResult
    func saveNow() -> Bool {
        // A new checklist item without a title would hold everything back.
        if session.isPersistenceValid == false { view.endEditing(true) }
        return autosave.flush(session: session, isEnabled: store.isTaskDetailRouteValid(taskID))
    }

    /// The task changed elsewhere since the edit began.
    private func askAboutStaleDraft() {
        view.endEditing(true)
        session.prepareLatestDraft()
        guard session.pendingReloadDraft != nil else { return }
        let alert = UIAlertController(
            title: AppStrings.localized("task.editor.stale.title"),
            message: AppStrings.localized("task.editor.stale.reloadMessage"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: AppStrings.localized("task.editor.stale.reload"), style: .destructive
        ) { [session] _ in session.reloadLatestDraft() })
        alert.addAction(UIAlertAction(
            title: AppStrings.localized("task.editor.stale.keepEditing"), style: .cancel
        ) { [session] _ in session.pendingReloadDraft = nil })
        topmostPresented.present(alert, animated: true)
    }

    // MARK: - Sections

    override func makeSections() -> [ListSection] {
        guard let task = store.task(for: taskID) else { return [] }
        clock.refresh(isLive: store.hasActiveTimer(inTaskSubtree: taskID))
        // What a switch adds appears below that switch, not above the pointer.
        return [
            [ListSection(id: "identity", rows: [identityRow(task)])],
            [autosaveSection].compactMap(\.self),
            [form.checklistSection, form.notesSection, form.infoSection(), form.planSection, form.quantitySection],
            quantitySections,
            [form.recurrenceSection],
            [availabilitySection(task), forecastSection].compactMap(\.self),
            analyticsSections(task),
            [heatmapSection(task)],
        ].flatMap(\.self)
    }

    private func identityRow(_ task: TaskNode) -> ListRow {
        let draft = session.draft
        let kind = store.timerActionKind(for: task)
        let showsTimer = kind == .stop || store.isTaskAvailableForTracking(task)
        return .taskIdentity(.init(
            visual: TaskVisualPresentation(iconName: draft.iconName, colorHex: draft.colorHex),
            title: draft.title,
            titleError: session.titleError?.localizedDescription,
            path: draft.parentID.flatMap(store.task(for:)).map(store.path(for:)) ?? AppStrings.localized("task.root"),
            timer: showsTimer ? (kind, shell == .compact ? .iconOnly : .labeled) : nil,
            onTitleChange: { [session] in session.draft.title = $0 },
            onTitleEnd: { [weak self] in self?.commitField() },
            onSymbol: { [weak self] in self?.form.openSymbolPicker() },
            onTimer: { [context] in context.toggleTimer(for: task) }
        ))
    }

    private func availabilitySection(_ task: TaskNode) -> ListSection? {
        guard store.isTaskRecurrenceTemplate(task) else { return nil }
        return ListSection(
            id: "availability",
            footer: AppStrings.localized("task.recurrence.template.trackingUnavailable"),
            rows: [.text(
                id: "availability",
                title: AppStrings.localized("task.recurrence.template.title"),
                symbol: "calendar.badge.clock",
                titleColor: .secondaryLabel,
                identifier: "task.detail.trackingUnavailable"
            )]
        )
    }

    /// Why the visible edits are not saved. A field in use says so itself.
    private var autosaveSection: ListSection? {
        switch autosave.status {
        case let .failed(message):
            ListSection(id: "autosave", rows: [
                .detail(
                    id: "autosave.failure",
                    DetailRow(
                        icon: .init(symbol: "exclamationmark.triangle.fill", tint: .systemRed, style: .plain),
                        title: AppStrings.localized("task.autosave.failed"),
                        lines: [.body(message)]
                    ),
                    identifier: "task.detail.autosave.failure"
                ),
                .button(
                    id: "autosave.retry",
                    title: AppStrings.localized("task.autosave.retry"),
                    symbol: "arrow.clockwise",
                    identifier: "task.detail.autosave.retry"
                ) { [weak self] in self?.saveNow() },
            ])
        case .validationBlocked where isEditingText == false:
            ListSection(id: "autosave", rows: [.message(
                id: "autosave.invalid",
                text: AppStrings.localized("task.autosave.invalid"),
                identifier: "task.detail.autosave.invalid"
            )])
        default:
            nil
        }
    }

    private func heatmapSection(_: TaskNode) -> ListSection {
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
            isEnabled: isAvailable && isLimitReached == false,
            identifier: "task.detail.heatmapTracking"
        ) { [weak self, context, taskID] isOn in
            context.feedbackRouter.perform { try context.store.setTodayHeatmapTrackingEnabled(isOn, for: taskID) }
            // Puts the switch back when that failed.
            self?.reload()
        }]
        if isTracking {
            let colorHex = ownerID.flatMap(store.task(for:))?.colorHex ?? session.draft.colorHex
            rows.append(.control(
                id: "heatmap.palette",
                title: AppStrings.localized("task.detail.heatmap.palette"),
                make: { ActivityHeatmapPaletteView() }
            ) { (palette: ActivityHeatmapPaletteView) in
                palette.configure(colorHex: colorHex)
                palette.accessibilityIdentifier = "task.detail.heatmapPalette"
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
}
