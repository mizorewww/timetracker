import UIKit

/// The Inbox: a capture field, the open items in the user's order and the
/// completed ones behind a disclosure.
final class InboxViewController: ListViewController {
    private let context: SceneContext
    private var showsCompleted = false
    private var finishedPlaces = FinishedPlaces()
    /// The title that the item being typed in had before.
    private var titleBefore: String?

    private var store: TimeTrackerStore {
        context.store
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.inbox
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.keyboardDismissMode = .onDrag
        let blankView = UIView()
        blankView.backgroundColor = Theme.background
        blankView.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(UIView.endEditing)))
        collectionView.backgroundView = blankView
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveTypedTitle), name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    /// The app may not come back to end the editing.
    @objc private func saveTypedTitle() {
        for cell in collectionView.visibleCells { cell.firstDescendant(ChecklistRowView.self)?.saveTypedTitle() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        saveTypedTitle()
        finishedPlaces.settle()
        reload()
    }

    override func makeSections() -> [ListSection] {
        var open: [InboxItem] = []
        var completed: [InboxItem] = []
        for item in store.inboxItems {
            if finishedPlaces.isFinished(item.id, now: item.isCompleted) { completed.append(item) } else { open.append(item) }
        }
        var sections = [ListSection(id: "capture", rows: [captureRow])]

        if open.isEmpty == false {
            sections.append(ListSection(
                id: "open",
                rows: open.map(row),
                onReorder: { [weak self] in self?.reorder($0) }
            ))
        } else if completed.isEmpty {
            sections.append(ListSection(id: "empty", rows: [.text(
                id: "empty",
                title: AppStrings.localized("inbox.empty"),
                subtitle: AppStrings.localized("inbox.empty.description"),
                symbol: "tray"
            )]))
        }

        if completed.isEmpty == false {
            sections.append(ListSection(
                id: "completed",
                headerConfiguration: DisclosureHeaderView.configuration(
                    title: String.localizedStringWithFormat(
                        AppStrings.localized("tasks.completed.countFormat"), completed.count
                    ),
                    isExpanded: showsCompleted,
                    identifier: "inbox.completed.disclosure"
                ) { [weak self] in
                    self?.showsCompleted.toggle()
                    self?.reload()
                },
                rows: showsCompleted ? completed.map(row) : []
            ))
        }
        return sections
    }

    private var captureRow: ListRow {
        ListRow(id: "capture", content: "capture", configuration: { [context] _ in
            ViewConfiguration<InboxCaptureView>(
                insets: .init(top: 0, leading: 16, bottom: 0, trailing: 12), make: { InboxCaptureView() }
            ) { view in
                view.draft = UnfinishedDrafts.inbox
                view.onType = { UnfinishedDrafts.inbox = $0 }
                view.onSubmit = { [weak self] title in
                    guard context.addInboxItem(title: title) else { return false }
                    self?.reload()
                    // The field is cleared next, which scrolls to it.
                    DispatchQueue.main.async {
                        if let id = context.store.openInboxItems.last?.id { self?.revealRow("item.\(id.uuidString)") }
                    }
                    return true
                }
            }
        })
    }

    // MARK: - Items

    private func row(_ item: InboxItem) -> ListRow {
        let id = "item.\(item.id.uuidString)"
        let itemID = item.id
        let subtitle = contextSubtitle(for: item)
        let content = ChecklistRowView.Content(
            id: item.id,
            title: item.title,
            subtitle: subtitle,
            isCompleted: item.isCompleted,
            placeholder: AppStrings.localized("inbox.itemPlaceholder"),
            identifierPrefix: "inbox.item",
            onRename: { [weak self, context] title in
                guard let current = context.store.inboxItems.first(where: { $0.id == itemID }) else { return }
                if self?.titleBefore == nil { self?.titleBefore = current.title }
                context.feedbackRouter.perform { try context.store.updateInboxItemTitle(current, title: title) }
            },
            onToggle: { [weak self] in self?.toggle(item) },
            onEndEditing: { [weak self] in self?.finishRenaming(itemID) }
        )
        let menu = menuActions(for: item)
        var row = ListRow(
            id: id,
            content: [item.clientMutationID, item.title, item.isCompleted, subtitle, menu.map(\.title)] as [AnyHashable?],
            configuration: { _ in
                ViewConfiguration<ChecklistRowView>(insets: .zero, leadingOutset: CompletionButton.leadingInset) { row in
                    row.configure(content)
                }
            }
        )
        if item.isCompleted == false {
            row.leadingSwipe = [RowAction(
                title: AppStrings.localized("inbox.file"),
                swipeTitle: AppStrings.localized("inbox.swipe.file"),
                symbol: "tray.and.arrow.up",
                allowsFullSwipe: true,
                tint: .tintColor
            ) { [weak self] in self?.presentFilingPicker(for: item) }]
        }
        row.trailingSwipe = [RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true,
            allowsFullSwipe: false
        ) { [weak self] in self?.delete(item) }]
        row.menu = menu
        row.isReorderable = item.isCompleted == false
        row.menuButtonTitle = item.title
        return row
    }

    /// What was saved while typing is one step to undo.
    private func finishRenaming(_ itemID: UUID) {
        guard let before = titleBefore else { return }
        titleBefore = nil
        guard let title = store.inboxItems.first(where: { $0.id == itemID })?.title, title != before else { return }
        context.registerUndo(name: String(format: AppStrings.localized("undo.checklist.renamedFormat"), title)) { store in
            guard let latest = store.inboxItems.first(where: { $0.id == itemID }) else { return false }
            return try store.updateInboxItemTitle(latest, title: before)
        }
    }

    private func contextSubtitle(for item: InboxItem) -> String {
        let time = Calendar.current.isDateInToday(item.createdAt)
            ? TimeDisplayFormatter.hourMinute(item.createdAt)
            : TimeDisplayFormatter.monthDayHourMinute(item.createdAt)
        guard let trackedTaskID = item.trackedTaskID else { return time }
        let taskTitle = store.taskDisplay(for: trackedTaskID).title
        let context = String(format: AppStrings.localized("inbox.context.whileTrackingFormat"), taskTitle)
        return "\(time) · \(context)"
    }

    private func menuActions(for item: InboxItem) -> [RowAction] {
        var actions: [RowAction] = []
        if item.isCompleted == false {
            actions.append(RowAction(
                title: AppStrings.localized("inbox.file"),
                symbol: "tray.and.arrow.up"
            ) { [weak self] in self?.presentFilingPicker(for: item) })
        }
        actions.append(RowAction(
            title: AppStrings.localized(item.isCompleted ? "inbox.markOpen" : "inbox.markCompleted"),
            symbol: item.isCompleted ? "circle" : "checkmark.circle"
        ) { [weak self] in self?.toggle(item) })
        actions.append(RowAction(
            title: AppStrings.delete,
            symbol: "trash",
            isDestructive: true
        ) { [weak self] in self?.delete(item) })
        return actions
    }

    // MARK: - Commands

    private func toggle(_ item: InboxItem) {
        view.endEditing(true)
        let itemID = item.id
        let itemTitle = item.title
        let previousCompletedAt = item.completedAt
        let nextCompleted = item.isCompleted == false
        guard context.feedbackRouter.perform({
            try self.store.setInboxItemCompleted(itemID: itemID, isCompleted: nextCompleted)
        }) == true else { return }
        let messageKey = nextCompleted ? "tasks.undo.completedFormat" : "tasks.undo.reopenedFormat"
        let actionKey = nextCompleted ? "undo.task.completeFormat" : "undo.task.reopenFormat"
        let message = String(format: AppStrings.localized(messageKey), itemTitle)
        let actionName = String(format: AppStrings.localized(actionKey), itemTitle)
        context.registerUndo(name: actionName, message: message) {
            try $0.setInboxItemCompleted(
                itemID: itemID,
                isCompleted: nextCompleted == false,
                completedAt: previousCompletedAt
            )
        }
    }

    private func delete(_ item: InboxItem) {
        view.endEditing(true)
        let itemID = item.id
        let itemTitle = item.title
        guard context.feedbackRouter.perform({ try self.store.deleteInboxItem(itemID: itemID) }) == true else {
            return
        }
        let message = String(format: AppStrings.localized("tasks.undo.deletedFormat"), itemTitle)
        let actionName = String(format: AppStrings.localized("undo.task.deleteFormat"), itemTitle)
        context.registerUndo(name: actionName, message: message) {
            try $0.restoreDeletedInboxItem(itemID: itemID)
        }
    }

    private func reorder(_ rowIDs: [String]) {
        let previousIDs = store.openInboxItems.map(\.id)
        let shownIDs = rowIDs.compactMap { UUID(uuidString: String($0.dropFirst("item.".count))) }
        // Those that were ticked or opened again just now go where they belong.
        let itemIDs = shownIDs.filter(previousIDs.contains) + previousIDs.filter { shownIDs.contains($0) == false }
        finishedPlaces.settle()
        guard context.feedbackRouter.perform({ try store.reorderInboxItems(itemIDs) }) == true else { return }
        func title(_ rowID: String) -> String? {
            store.openInboxItems.first { rowID == "item.\($0.id.uuidString)" }?.title
        }
        let name = String(format: AppStrings.localized("undo.task.moveFormat"), movedRowID.flatMap(title) ?? "")
        context.registerUndo(name: name, message: movedMessage(in: rowIDs, title: title)) { store in
            guard Set(store.openInboxItems.map(\.id)) == Set(previousIDs) else { return false }
            return try store.reorderInboxItems(previousIDs)
        }
    }

    /// The baseline is taken before the picker opens, so an item changed
    /// meanwhile is not moved.
    private func routeBaseline(for item: InboxItem) -> InboxManualRouteBaseline? {
        // Saves a title still being typed first.
        view.endEditing(true)
        return store.openInboxItems.first { $0.id == item.id }.map { InboxManualRouteBaseline(item: $0) }
    }

    private func presentFilingPicker(for item: InboxItem) {
        guard let baseline = routeBaseline(for: item) else { return }
        context.presentationRouter.present(.taskLocationPicker(TaskLocationPickerPresentation(
            title: String(format: AppStrings.localized("inbox.file.titleFormat"), item.title),
            onChecklist: { [weak self] taskID in
                self?.route(baseline, to: .checklist(taskID: taskID)) ?? false
            },
            onSelect: { [weak self] destination in
                let routeDestination: InboxManualRouteDestination? = switch destination {
                case let .parent(parentID): .childTask(parentTaskID: parentID)
                case let .root(categoryID?): .category(categoryID: categoryID)
                case .root(categoryID: nil): nil
                }
                return self?.route(baseline, to: routeDestination) ?? false
            }
        )))
    }

    @discardableResult
    private func route(_ baseline: InboxManualRouteBaseline, to destination: InboxManualRouteDestination?) -> Bool {
        let (messageKey, name): (String, String?) = switch destination {
        case let .category(categoryID): ("inbox.filed.categoryFormat", store.taskCategory(for: categoryID)?.title)
        case nil: ("inbox.filed.categoryFormat", nil)
        case let .childTask(parentTaskID): ("inbox.filed.subtaskFormat", store.task(for: parentTaskID)?.title)
        case let .checklist(taskID): ("inbox.filed.checklistFormat", store.task(for: taskID)?.title)
        }
        let itemTitle = store.openInboxItems.first(where: { $0.id == baseline.itemID })?.title ?? ""
        guard let outcome = context.feedbackRouter.perform({
            try self.store.routeInboxItem(baseline: baseline, destination: destination)
        }) else { return false }
        context.registerUndo(
            name: String(format: AppStrings.localized("undo.inbox.filedFormat"), itemTitle),
            message: String(format: AppStrings.localized(messageKey), name ?? AppStrings.localized("task.noCategory"))
        ) {
            try $0.undoRouteInboxItem(itemID: baseline.itemID, outcome: outcome)
            return true
        }
        return true
    }
}
