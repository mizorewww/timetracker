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
    var note: TaskRowContent.Note {
        .init(symbol: systemImage, text: title)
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

extension TimeTrackerStore {
    /// Which round of a focus the running timer belongs to.
    func focusNote(for segment: TimeSegment) -> TaskRowContent.Note? {
        focusRun(of: segment).map { .init(symbol: "flame.fill", text: pomodoroProgressText(for: $0)) }
    }
}

/// What rows show of a task besides its record, for all visible tasks at once.
struct TaskManagementRowSupplementProjection {
    let recurrenceRoleByTaskID: [UUID: TaskManagementRecurrenceRole]
    let quantityProgressByTaskID: [UUID: TaskQuantityProgressSnapshot]

    @MainActor
    init(store: TimeTrackerStore) {
        recurrenceRoleByTaskID = TaskManagementRecurrenceRole.index(
            rules: store.taskRecurrenceRules,
            occurrences: store.taskRecurrenceOccurrences,
            incompleteTemplateTaskIDs: store.incompleteRecurrenceTemplateTaskIDs,
            incompleteGeneratedTaskIDs: store.incompleteRecurrenceGeneratedTaskIDs
        )
        quantityProgressByTaskID = store.visibleTaskQuantityProgressByTaskID()
    }
}
