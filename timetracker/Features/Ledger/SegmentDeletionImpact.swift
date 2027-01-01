import UIKit

enum SegmentDeletionImpact: Equatable {
    case historicalRecord
    case runningTimer
    case activeFocusSession

    init(baseline: SegmentEditorDraftBaseline) {
        if baseline.pomodoroPhase != nil {
            self = .activeFocusSession
        } else if baseline.endedAt == nil {
            self = .runningTimer
        } else {
            self = .historicalRecord
        }
    }

    var confirmationMessage: String {
        let key = switch self {
        case .historicalRecord:
            "segment.delete.confirm.message"
        case .runningTimer:
            "segment.delete.confirm.runningMessage"
        case .activeFocusSession:
            "segment.delete.confirm.focusMessage"
        }
        return AppStrings.localized(key)
    }

    var confirmationTitle: String {
        let key = switch self {
        case .historicalRecord:
            "segment.delete.confirm.title"
        case .runningTimer:
            "segment.delete.confirm.runningTitle"
        case .activeFocusSession:
            "segment.delete.confirm.focusTitle"
        }
        return AppStrings.localized(key)
    }

    var confirmationActionTitle: String {
        let key = switch self {
        case .historicalRecord:
            "segment.delete.action"
        case .runningTimer:
            "segment.delete.action.running"
        case .activeFocusSession:
            "segment.delete.action.focus"
        }
        return AppStrings.localized(key)
    }
}

extension UIViewController {
    /// The one question before a time record is deleted. It says which one.
    func confirmDeletion(of baseline: SegmentEditorDraftBaseline, in store: TimeTrackerStore, action: @escaping () -> Void) {
        let impact = SegmentDeletionImpact(baseline: baseline)
        confirm(
            title: impact.confirmationTitle,
            message: "\(store.recordName(baseline))\n\(impact.confirmationMessage)",
            actionTitle: impact.confirmationActionTitle,
            action: action
        )
    }
}

extension TimeTrackerStore {
    /// The task of a time record, and from when to when it goes, with the day unless that is today.
    func recordName(_ record: SegmentEditorDraftBaseline) -> String {
        let title = ledgerDomainStore.segment(for: record.segmentID).map(displayTitle(for:)) ?? taskDisplay(for: record.taskID).title
        let calendar = Calendar.current
        let start = calendar.isDateInToday(record.startedAt)
            ? TimeDisplayFormatter.hourMinute(record.startedAt) : TimeDisplayFormatter.monthDayHourMinute(record.startedAt)
        let end = record.endedAt.map {
            calendar.isDate($0, inSameDayAs: record.startedAt)
                ? TimeDisplayFormatter.hourMinute($0) : TimeDisplayFormatter.monthDayHourMinute($0)
        }
        return "\(title) · \(start)–\(end ?? AppStrings.localized("common.now"))"
    }
}
