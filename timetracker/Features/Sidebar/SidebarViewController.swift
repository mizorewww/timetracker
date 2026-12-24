import UIKit

/// The split shell's sidebar: destinations, Settings and the task tree.
final class SidebarViewController: ListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private var expandedTaskIDs: Set<UUID> = []
    private var collapsedSectionIDs: Set<String> = []
    /// The route and tree the selected task was last revealed for.
    private var revealed: (taskID: UUID?, treeRevision: UInt64)?
    private var revealedNewTaskID: UUID?

    init(context: SceneContext) {
        self.context = context
        super.init(appearance: .sidebar)
        title = AppStrings.appName
    }

    override func updateProperties() {
        let previousTaskID = revealed?.taskID
        let newTaskID = store.createdTaskID == revealedNewTaskID ? nil : store.createdTaskID
        if let newTaskID {
            revealedNewTaskID = newTaskID
            store.reveal(newTaskID, expandedTaskIDs: &expandedTaskIDs, collapsedSectionIDs: &collapsedSectionIDs)
        }
        super.updateProperties()
        guard let taskID = newTaskID ?? (revealed?.taskID == previousTaskID ? nil : revealed?.taskID),
              cell(forRow: taskID.uuidString) == nil else { return }
        scrollToRow(taskID.uuidString)
    }

    override func makeSections() -> [ListSection] {
        // The Focus badge counts one day's rounds.
        clock.refresh(isLive: false)
        // Another page keeps the Tasks route while it is open in the tab shell.
        let openTaskID = store.desktopDestination == .tasks ? store.tasksRoute?.taskID : nil
        let selectedTaskID = openTaskID.flatMap { store.isTaskDetailRouteValid($0) ? $0 : nil }
        revealIfNeeded(selectedTaskID)

        let destinations = TimeTrackerStore.DesktopDestination.allCases.map { destination in
            destinationRow(
                destination,
                isSelected: selectedTaskID == nil && destination == store.desktopDestination
            )
        }
        let main = ListSection(id: "destinations", rows: destinations + [settingsRow()])
        return [main] + store.taskTreeSections(expandedTaskIDs: expandedTaskIDs).map { section in
            let isExpanded = collapsedSectionIDs.contains(section.id) == false
            return ListSection(
                id: section.id,
                headerConfiguration: TaskCategoryHeaderView.configuration(
                    for: section,
                    isExpanded: section.rows.isEmpty ? nil : isExpanded,
                    identifier: "sidebar.category.disclosure.\(section.id)",
                    onToggle: { [weak self] in
                        self?.collapsedSectionIDs.toggle(section.id)
                        self?.reload()
                    }
                ),
                rows: isExpanded ? section.rows.compactMap { taskRow($0, selectedTaskID: selectedTaskID) } : []
            )
        }
    }

    private func destinationRow(
        _ destination: TimeTrackerStore.DesktopDestination,
        isSelected: Bool
    ) -> ListRow {
        let count = count(for: destination)
        var row = ListRow(
            id: destination.rawValue,
            content: [destination.title, count.map(String.init), isSelected.description] as [String?],
            configuration: { _ in
                ViewConfiguration<SidebarDestinationView>(
                    insets: .init(top: 6, leading: 16, bottom: 6, trailing: 16),
                    minimumHeight: Theme.minimumTarget
                ) { view in
                    view.configure(
                        title: destination.title,
                        visual: destination.visual,
                        count: count,
                        isSelected: isSelected
                    )
                }
            },
            identifier: "sidebar.\(destination.rawValue)",
            onSelect: { [weak self, store] in
                // Selecting the open page again leads back to its start.
                if isSelected {
                    let page = self?.splitViewController?.viewController(for: .secondary) as? UINavigationController
                    page?.popToRootViewController(animated: true)
                }
                store.showDestination(destination)
            }
        )
        row.isSelected = isSelected
        return row
    }

    private func settingsRow() -> ListRow {
        var row = ListRow(
            id: "settings",
            content: "settings",
            configuration: { _ in
                ViewConfiguration<SidebarDestinationView>(
                    insets: .init(top: 6, leading: 16, bottom: 6, trailing: 16),
                    minimumHeight: Theme.minimumTarget
                ) { $0.configure(title: AppStrings.settings, visual: .settings, count: nil, isSelected: false) }
            },
            identifier: "sidebar.Settings",
            onSelect: { [context] in context.presentationRouter.present(.settings) }
        )
        row.actsOnFocus = false
        return row
    }

    private func taskRow(_ model: TaskTreeRowModel, selectedTaskID: UUID?) -> ListRow? {
        guard let task = store.task(for: model.taskID) else { return nil }
        let taskID = task.id
        let progress = store.checklistProgress(for: taskID)
        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        content.context = .hierarchical
        content.depth = model.depth
        content.disclosure = .init(hasChildren: model.hasChildren, isExpanded: model.isExpanded)
        content.disclosureIdentifier = "sidebar.disclosure.\(taskID.uuidString)"
        content.checklist = progress.totalCount > 0 ? progress : nil
        content.isRunning = store.showsRunningMark(for: model)
        content.isOpen = taskID == selectedTaskID
        content.accessibilityValue = ListFormatter.localizedString(byJoining: [
            content.isRunning ? AppStrings.running : nil,
            content.checklist?.label,
            model.childCount > 0
                ? String.localizedStringWithFormat(AppStrings.localized("tasks.childCount"), model.childCount)
                : nil,
        ].compactMap(\.self))

        var row = ListRow.task(
            content,
            style: .sidebar,
            identifier: "sidebar.task.\(taskID.uuidString)",
            actions: TaskActions(task: task, context: context),
            onToggleExpansion: { [weak self] in
                self?.expandedTaskIDs.toggle(taskID)
                self?.reload()
            },
            onSelect: { [store] in
                // Selecting the open task again must not rebuild its detail.
                guard taskID != selectedTaskID else { return }
                store.openTaskDetail(taskID)
            }
        )
        row.isSelected = content.isOpen
        return row
    }

    /// Opens the ancestors and the category of a newly opened or moved task.
    private func revealIfNeeded(_ taskID: UUID?) {
        // Read the tree first: only that is observed.
        _ = store.taskTreeReadIndex
        let revision = store.taskTreeReadIndexRevision
        guard revealed?.taskID != taskID || revealed?.treeRevision != revision else { return }
        revealed = (taskID, revision)
        guard let taskID else { return }
        store.reveal(taskID, expandedTaskIDs: &expandedTaskIDs, collapsedSectionIDs: &collapsedSectionIDs)
    }

    private func count(for destination: TimeTrackerStore.DesktopDestination) -> Int? {
        let count = switch destination {
        case .today: store.activeSegments.count
        case .inbox: store.openInboxItemCount
        case .tasks: store.visibleTaskCount
        case .pomodoro: store.completedPomodoroCount(on: clock.now)
        case .analytics: 0
        }
        return count == 0 ? nil : count
    }
}

private final class SidebarDestinationView: UIStackView {
    private let icon = IconTileView(size: 30)
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private var shown: (title: String, isSelected: Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.numberOfLines = 0
        countLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        countLabel.textColor = .secondaryLabel
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        for label in [titleLabel, countLabel] {
            label.adjustsFontForContentSizeCategory = true
        }
        [icon, titleLabel, countLabel].forEach(addArrangedSubview)
        spacing = 12
        alignment = .center
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, visual: DestinationVisual, count: Int?, isSelected: Bool) {
        titleLabel.text = title
        countLabel.text = count.map { $0.formatted() }
        icon.configure(symbol: visual.symbolName, tint: visual.tint, style: .solid)
        if let shown, shown.title == title, isSelected, shown.isSelected == false { icon.bounce() }
        shown = (title, isSelected)
        accessibilityLabel = title
        accessibilityValue = countLabel.text
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
