import Foundation
import UserNotifications

/// The end of the running focus or break.
nonisolated struct PomodoroPhaseEnd: Equatable, Sendable {
    let title: String
    let taskTitle: String
    let date: Date
}

/// Tells the user that a focus or a break is over, also while the app is away.
enum PomodoroPhaseNotification {
    private static let prefix = "pomodoro.phaseEnd."

    static func schedule(_ end: PomodoroPhaseEnd?) async throws {
        let center = UNUserNotificationCenter.current()
        let identifier = end.map { prefix + String(Int($0.date.timeIntervalSince1970)) }
        // The one that is due right now belongs to the phase that just ended.
        let soon = Date() + 2
        let stale = await center.pendingNotificationRequests().filter { request in
            guard request.identifier.hasPrefix(prefix), request.identifier != identifier else { return false }
            let date = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            return date.map { $0 > soon } ?? false
        }
        center.removePendingNotificationRequests(withIdentifiers: stale.map(\.identifier))
        guard let end, let identifier else { return }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            NotificationAuthorization.requestIfNeeded()
            return
        case .denied:
            return
        default:
            break
        }
        let content = UNMutableNotificationContent()
        content.title = end.title
        content.body = end.taskTitle
        content.sound = .default
        content.userInfo = [TaskReminderNotification.deepLinkURLUserInfoKey: "timetracker://open/pomodoro"]
        // Rounded up: the phase must be over when the notification is opened.
        let date = Date(timeIntervalSince1970: end.date.timeIntervalSince1970.rounded(.up))
        try await center.add(UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(
                // With the time zone the date stays right after a flight.
                dateMatching: Calendar.current.dateComponents(
                    [.timeZone, .year, .month, .day, .hour, .minute, .second], from: date
                ),
                repeats: false
            )
        ))
    }
}
