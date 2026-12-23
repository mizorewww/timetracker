import Foundation

enum TaskManagementRecurrenceRole: Equatable {
    case template
    case generated(TaskRecurrenceOccurrenceSnapshot?)

    var title: String {
        title(relativeTo: Date())
    }

    func title(relativeTo now: Date) -> String {
        switch self {
        case .template:
            return AppStrings.localized("task.recurrence.row.template")
        case .generated(nil):
            return AppStrings.localized("task.recurrence.row.generated")
        case let .generated(.some(occurrence)):
            guard let timeZone = TimeZone(
                identifier: occurrence.timeZoneIdentifier
            ) else {
                return AppStrings.localized("task.recurrence.row.generated")
            }
            if occurrence.dayKey == TaskRecurrenceDayKey.value(
                for: now,
                timeZone: timeZone
            ) {
                return AppStrings.localized("task.recurrence.row.today")
            }
            return String.localizedStringWithFormat(
                AppStrings.localized(
                    "task.recurrence.row.generatedDateFormat"
                ),
                occurrence.formattedDateText()
            )
        }
    }

    var systemImage: String {
        switch self {
        case .template: "calendar.badge.clock"
        case .generated: "calendar.badge.checkmark"
        }
    }

    @MainActor
    static func index(
        rules: [TaskRecurrenceRule],
        occurrences: [TaskRecurrenceOccurrence],
        incompleteTemplateTaskIDs: Set<UUID>,
        incompleteGeneratedTaskIDs: Set<UUID>
    ) -> [UUID: Self] {
        var result: [UUID: Self] = [:]
        for occurrence in occurrences {
            result[occurrence.generatedTaskID] = .generated(TaskRecurrenceOccurrenceSnapshot(occurrence: occurrence))
        }
        for taskID in incompleteGeneratedTaskIDs {
            result[taskID] = .generated(nil)
        }
        for taskID in incompleteTemplateTaskIDs.union(rules.map(\.templateTaskID)) {
            result[taskID] = .template
        }
        return result
    }
}

struct TaskManagementRowSupplement {
    let recurrenceRole: TaskManagementRecurrenceRole?
    let quantityProgress: TaskQuantityProgressSnapshot?
}

struct TaskManagementRowSupplementProjection {
    private let recurrenceRolesByTaskID: [
        UUID: TaskManagementRecurrenceRole
    ]
    private let quantityProgressByTaskID: [
        UUID: TaskQuantityProgressSnapshot
    ]

    @MainActor
    init(store: TimeTrackerStore) {
        recurrenceRolesByTaskID = TaskManagementRecurrenceRole.index(
            rules: store.taskRecurrenceRules,
            occurrences: store.taskRecurrenceOccurrences,
            incompleteTemplateTaskIDs: store.incompleteRecurrenceTemplateTaskIDs,
            incompleteGeneratedTaskIDs: store.incompleteRecurrenceGeneratedTaskIDs
        )
        quantityProgressByTaskID =
            store.visibleTaskQuantityProgressByTaskID()
    }

    func supplement(for taskID: UUID) -> TaskManagementRowSupplement {
        TaskManagementRowSupplement(
            recurrenceRole: recurrenceRolesByTaskID[taskID],
            quantityProgress: quantityProgressByTaskID[taskID]
        )
    }
}

struct TaskManagementRowPresentation {
    let identity: TaskIdentityPresentation
    let progress: ChecklistProgress
    let rollup: TaskRollup?
    let workedSeconds: Int
    let childCount: Int
    let isRunning: Bool
    var recurrenceRole: TaskManagementRecurrenceRole?
    var quantityProgress: TaskQuantityProgressSnapshot?

    var quantityProgressText: String? {
        guard let quantityProgress else { return nil }
        return String.localizedStringWithFormat(
            AppStrings.localized("task.quantity.row.progressFormat"),
            Int64(quantityProgress.totalAmount),
            Int64(quantityProgress.targetAmount),
            quantityProgress.unitLabel
        )
    }
}
