import CoreGraphics
import Foundation
import UIKit

/// Local drag-and-drop payload shared across the timeline canvas, tray, All-Day bar, and `WeekStripView`.
final class TimelineDragPayload: NSObject {
    enum Source {
        case scheduledLine(lineID: UUID, durationMinutes: Int, grabOffsetY: CGFloat)
        case unscheduledLine(lineID: UUID, durationMinutes: Int)
        case inboxItem(itemID: UUID, title: String)
        case dueTask(taskID: UUID, title: String, durationMinutes: Int)
    }

    let source: Source

    init(source: Source) {
        self.source = source
        super.init()
    }

    var durationMinutes: Int {
        switch source {
        case let .scheduledLine(_, minutes, _), let .unscheduledLine(_, minutes), let .dueTask(_, _, minutes):
            max(TimelineDateMath.minimumBlockMinutes, minutes)
        case .inboxItem:
            TimelineDateMath.defaultBlockMinutes
        }
    }

    var grabOffsetY: CGFloat {
        if case let .scheduledLine(_, _, offset) = source { return offset }
        return 0
    }

    var draggedLineID: UUID? {
        switch source {
        case let .scheduledLine(id, _, _), let .unscheduledLine(id, _): id
        case .inboxItem, .dueTask: nil
        }
    }

    static func from(_ session: any UIDropSession) -> TimelineDragPayload? {
        session.items.first?.localObject as? TimelineDragPayload
    }

    func makeDragItem(title: String) -> UIDragItem {
        let item = UIDragItem(itemProvider: NSItemProvider(object: title as NSString))
        item.localObject = self
        return item
    }
}
