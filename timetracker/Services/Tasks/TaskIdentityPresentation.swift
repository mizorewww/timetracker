import Foundation

nonisolated struct TaskIdentityText: Equatable, Sendable {
    let primary: String
    let secondary: String?
}

nonisolated struct TaskVisualPresentation: Hashable, Sendable {
    /// Of a task without its own, or with one that the catalog does not have. The checkmark of the checklist would look done.
    static let newTaskSymbolName = TaskSymbolDefaults.defaultIconName

    let symbolName: String
    let colorHex: String

    init(iconName: String?, colorHex: String?) {
        symbolName = ChecklistVisualSanitizer.sanitizedIcon(iconName, fallback: Self.newTaskSymbolName)
        self.colorHex = ChecklistVisualSanitizer.sanitizedColor(colorHex)
    }
}

/// Single display resolver for time records (title, path, icon, color),
/// handling live tasks, unassigned records, and unavailable tasks uniformly.
nonisolated struct TrackedTaskDisplay: Equatable, Sendable {
    static var unassignedTitle: String {
        AppStrings.localized("task.unassigned")
    }

    let title: String
    let path: String
    let iconName: String?
    let colorHex: String?
    let isUnassigned: Bool

    var visual: TaskVisualPresentation {
        TaskVisualPresentation(iconName: iconName, colorHex: colorHex)
    }

    static func resolve(
        taskID: UUID,
        taskTitle: String?,
        parentPath: String?,
        iconName: String?,
        colorHex: String?,
        titleSnapshot: String? = nil
    ) -> TrackedTaskDisplay {
        if taskID == TimeSession.unassignedTaskID {
            return TrackedTaskDisplay(
                title: unassignedTitle,
                path: "",
                iconName: UnassignedTask.iconName,
                colorHex: UnassignedTask.colorHex,
                isUnassigned: true
            )
        }
        if let taskTitle {
            return TrackedTaskDisplay(
                title: taskTitle,
                path: parentPath ?? "",
                iconName: iconName,
                colorHex: colorHex,
                isUnassigned: false
            )
        }
        let fallbackTitle = titleSnapshot?.isEmpty == false ? titleSnapshot! : AppStrings.localized("task.unavailable")
        return TrackedTaskDisplay(
            title: fallbackTitle,
            path: AppStrings.localized("task.unavailable.path"),
            iconName: nil,
            colorHex: nil,
            isUnassigned: false
        )
    }

    static func resolve(
        taskID: UUID,
        task: TaskNode?,
        parentPath: String?,
        titleSnapshot: String? = nil
    ) -> TrackedTaskDisplay {
        resolve(
            taskID: taskID,
            taskTitle: task?.title,
            parentPath: parentPath,
            iconName: task?.iconName,
            colorHex: task?.colorHex,
            titleSnapshot: titleSnapshot
        )
    }
}

nonisolated struct TaskIdentityPresentation: Hashable, Sendable {
    enum Context: Hashable, Sendable {
        /// The surrounding tree already communicates ancestry.
        case hierarchical
        /// A standalone row or tile needs a separate parent breadcrumb.
        case standard
        /// A single text line must carry the complete identity.
        case compact
    }

    let id: UUID
    let title: String
    let parentPath: String?
    let fullPath: String
    let visual: TaskVisualPresentation

    init(
        id: UUID,
        title: String,
        parentPath: String?,
        fullPath: String,
        visual: TaskVisualPresentation
    ) {
        self.id = id
        self.title = title
        self.parentPath = parentPath.flatMap { $0.isEmpty ? nil : $0 }
        self.fullPath = fullPath.isEmpty ? title : fullPath
        self.visual = visual
    }

    func text(for context: Context) -> TaskIdentityText {
        switch context {
        case .hierarchical:
            TaskIdentityText(primary: title, secondary: nil)
        case .standard:
            TaskIdentityText(primary: title, secondary: parentPath)
        case .compact:
            TaskIdentityText(primary: fullPath, secondary: nil)
        }
    }
}

nonisolated extension TaskTreeIndexes {
    func taskIdentityPresentation(for taskID: UUID) -> TaskIdentityPresentation? {
        guard let task = taskByID[taskID] else { return nil }
        return TaskIdentityPresentation(
            id: task.id,
            title: task.title,
            parentPath: taskParentPathByID[taskID],
            fullPath: taskPathByID[taskID] ?? task.title,
            visual: TaskVisualPresentation(
                iconName: task.iconName,
                colorHex: task.colorHex
            )
        )
    }
}
