import UIKit

/// The split shell's sidebar: destinations, Settings and the task tree.
/// Keeps tree expansion while sharing subtask progress counts and collapsed
/// "Completed n" handling with `TasksViewController`.
final class SidebarViewController: ListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private var expandedTaskIDs: Set<UUID> = []
    private var collapsedSectionIDs: Set<String> = []
    private var expandedCompletedSectionIDs: Set<String> = []
    /// The selected task and what was above it when it was last revealed.
    private var revealed: (taskID: UUID?, place: [UUID])?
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
        // A task opened on another page belongs to that page.
        let openTaskID = store.desktopDestination == .tasks ? store.openTaskPaths[.tasks]?.last : nil
        let selectedTaskID = openTaskID.flatMap { store.isTaskDetailRouteValid($0) ? $0 : nil }
        revealIfNeeded(selectedTaskID)

        let destinations = TimeTrackerStore.DesktopDestination.allCases.map { destination in
            destinationRow(
                destination,
                isSelected: selectedTaskID == nil && destination == store.desktopDestination
            )
        }
        let main = ListSection(id: "destinations", rows: destinations + [settingsRow()])
        return [main] + store.taskTreeReadIndex.sections.map { section in
            let isExpanded = collapsedSectionIDs.contains(section.id) == false
            return ListSection(
                id: section.id,
                headerConfiguration: TaskCategoryHeaderView.configuration(
                    for: section,
                    isExpanded: isExpanded,
                    onToggle: { [weak self] in
                        self?.collapsedSectionIDs.toggle(section.id)
                        self?.reload()
                    }
                ),
                rows: isExpanded ? rows(for: section, selectedTaskID: selectedTaskID) : []
            )
        }
    }

    private func rows(for section: TaskTreeSection, selectedTaskID: UUID?) -> [ListRow] {
        let partition = store.partitionedRootTasks(in: section)
        var result = treeModels(below: partition.openRootTaskIDs)
            .compactMap { taskRow($0, selectedTaskID: selectedTaskID) }

        let completedIDs = partition.completedRootTaskIDs
        if completedIDs.isEmpty == false {
            let isShowingCompleted = expandedCompletedSectionIDs.contains(section.id)
            result.append(completedToggleRow(
                sectionID: section.id,
                count: completedIDs.count,
                isExpanded: isShowingCompleted
            ))
            if isShowingCompleted {
                result += treeModels(below: completedIDs)
                    .compactMap { taskRow($0, selectedTaskID: selectedTaskID) }
            }
        }
        return result
    }

    private func treeModels(below rootTaskIDs: [UUID]) -> [TaskTreeRowModel] {
        var models: [TaskTreeRowModel] = []
        var pending = rootTaskIDs.reversed().map { (taskID: $0, depth: 0) }
        while let current = pending.popLast() {
            let children = store.nonGeneratedChildren(of: current.taskID)
            let isExpanded = expandedTaskIDs.contains(current.taskID)
            models.append(TaskTreeRowModel(
                taskID: current.taskID,
                depth: current.depth,
                childCount: children.count,
                isExpanded: isExpanded
            ))
            if isExpanded {
                pending += children.reversed().map { ($0.id, current.depth + 1) }
            }
        }
        return models
    }

    private func completedToggleRow(sectionID: String, count: Int, isExpanded: Bool) -> ListRow {
        let title = String.localizedStringWithFormat(
            AppStrings.localized("tasks.completed.countFormat"),
            count
        )
        var row = ListRow(
            id: "sidebar.completed.\(sectionID)",
            content: [title, isExpanded.description],
            configuration: { state in
                var config = UIListContentConfiguration.cell()
                config.text = title
                config.textProperties.font = .preferredFont(forTextStyle: .footnote)
                config.textProperties.color = .secondaryLabel
                return config.updated(for: state)
            },
            isExpanded: isExpanded,
            onSelect: { [weak self] in
                self?.expandedCompletedSectionIDs.toggle(sectionID)
                self?.reload()
            }
        )
        row.actsOnFocus = false
        row.accessibilityHint = AppStrings.localized(isExpanded ? "tasks.collapse" : "tasks.expand")
        return row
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
            onSelect: { [store] in store.chooseDestination(destination) }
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
            onSelect: { [context] in context.presentationRouter.present(.settings(nil)) }
        )
        row.actsOnFocus = false
        return row
    }

    private func taskRow(_ model: TaskTreeRowModel, selectedTaskID: UUID?) -> ListRow? {
        guard let task = store.task(for: model.taskID) else { return nil }
        let taskID = task.id
        let target = store.rowActionTarget(for: task)
        let subtaskProgress = store.subtaskProgress(for: taskID)
        var content = TaskRowContent(identity: store.taskIdentityPresentation(for: task))
        content.context = .hierarchical
        content.depth = model.depth
        content.disclosure = .init(hasChildren: model.hasChildren, isExpanded: model.isExpanded)

        let completedDateText = task.isCompleted ? task.completedAt.map { TaskAttributeFormatter.completedDateText($0) } : nil
        if let completedDateText {
            content.trailingCaption = completedDateText
        } else if let subtaskProgress {
            content.trailingCaption = subtaskProgress.label
        }

        if target.isRepeating {
            content.note = .init(symbol: "repeat", text: AppStrings.localized("task.recurrence.row.generated"))
        }
        content.isRunning = store.showsRunningMark(for: model)
            || store.activeSegment(for: target.actionTask.id) != nil
        content.isOpen = taskID == selectedTaskID
        content.accessibilityValue = ListFormatter.localizedString(byJoining: [
            content.note?.text,
            content.isRunning ? AppStrings.running : nil,
            subtaskProgress?.spokenLabel,
            completedDateText.map { String(format: AppStrings.localized("tasks.completedOnFormat"), $0) },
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
        let categoryID = taskID.flatMap(store.task(for:)).flatMap(store.effectiveCategory(for:))?.id
        let place = (taskID.map(store.ancestorTaskIDs(for:)) ?? []) + [categoryID].compactMap(\.self)
        guard revealed?.taskID != taskID || revealed?.place != place else { return }
        revealed = (taskID, place)
        guard let taskID else { return }
        store.reveal(taskID, expandedTaskIDs: &expandedTaskIDs, collapsedSectionIDs: &collapsedSectionIDs)
        if let task = store.task(for: taskID) {
            let root = store.rootTask(for: task)
            if root.isCompleted,
               let section = store.taskTreeReadIndex.sections.first(where: { $0.rootTaskIDs.contains(root.id) })
            {
                expandedCompletedSectionIDs.insert(section.id)
            }
        }
    }

    private func count(for destination: TimeTrackerStore.DesktopDestination) -> Int? {
        let count = switch destination {
        case .today: store.activeSegments.count
        case .inbox: store.openInboxItemCount
        case .tasks: store.visibleTaskCount
        case .pomodoro: store.completedFocusRoundCount(now: clock.now)
        case .analytics: 0
        }
        return count == 0 ? nil : count
    }
}

private final class SidebarDestinationView: UIStackView {
    private let icon = IconView()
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
        icon.configure(symbol: visual.symbolName, tint: visual.tint)
        if let shown, shown.title == title, isSelected, shown.isSelected == false { icon.bounce() }
        shown = (title, isSelected)
        accessibilityLabel = title
        accessibilityValue = countLabel.text
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
