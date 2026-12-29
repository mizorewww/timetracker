import Foundation
import UserNotifications

/// A pending local notification for a task reminder (either a single task or
/// one upcoming occurrence of a repeating task template).
nonisolated struct ScheduledTaskReminder: Equatable, Hashable, Sendable {
    let identifier: String
    let taskID: UUID
    let title: String
    let body: String
    let date: Date
    let timeZoneIdentifier: String

    var deepLinkURLString: String {
        "timetracker://task/\(taskID.uuidString)"
    }
}

/// Shared one-shot permission request so Pomodoro and task reminders never
/// prompt concurrently.
@MainActor
enum NotificationAuthorization {
    private static var isRequesting = false

    /// Whether the user turned the app's notifications off, so that nothing rings.
    static var isDenied: Bool {
        get async {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
    }

    static func requestIfNeeded() {
        guard isRequesting == false else { return }
        isRequesting = true
        Task {
            defer { isRequesting = false }
            guard await (try? UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
            else { return }
            CommittedMutationSystemProjectionScheduler.shared.enqueue(events: [], forcedSinks: [.notification])
        }
    }
}

/// Synchronizes task reminder notifications with `UNUserNotificationCenter`:
/// removes stale requests, adds missing ones, and replaces changed ones.
enum TaskReminderNotification {
    nonisolated static let identifierPrefix = "task.reminder."
    nonisolated static let deepLinkURLUserInfoKey = "deepLinkURL"
    /// iOS/macOS keep at most 64 pending local notifications per app.
    nonisolated static let maximumScheduledReminders = 50

    static func schedule(_ reminders: [ScheduledTaskReminder]) async throws {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(identifierPrefix) }
        let desired = Array(reminders.prefix(maximumScheduledReminders))
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.identifier, $0) })
        let pendingByID = Dictionary(uniqueKeysWithValues: pending.map { ($0.identifier, $0) })

        let staleIdentifiers = pending.map(\.identifier).filter { desiredByID[$0] == nil }
        if staleIdentifiers.isEmpty == false {
            center.removePendingNotificationRequests(withIdentifiers: staleIdentifiers)
        }

        guard desired.isEmpty == false else { return }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            NotificationAuthorization.requestIfNeeded()
            return
        case .denied:
            return
        default:
            break
        }

        for reminder in desired {
            let dateComponents = triggerComponents(for: reminder)
            if let existing = pendingByID[reminder.identifier],
               matches(existing, reminder: reminder, dateComponents: dateComponents)
            {
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.userInfo = [deepLinkURLUserInfoKey: reminder.deepLinkURLString]
            let request = UNNotificationRequest(
                identifier: reminder.identifier,
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: false)
            )
            try await center.add(request)
        }
    }

    private static func triggerComponents(for reminder: ScheduledTaskReminder) -> DateComponents {
        let timeZone = TimeZone(identifier: reminder.timeZoneIdentifier) ?? .autoupdatingCurrent
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents(
            [.timeZone, .year, .month, .day, .hour, .minute, .second],
            from: reminder.date
        )
    }

    private static func matches(
        _ existing: UNNotificationRequest,
        reminder: ScheduledTaskReminder,
        dateComponents: DateComponents
    ) -> Bool {
        guard existing.content.title == reminder.title,
              existing.content.body == reminder.body,
              (existing.content.userInfo[deepLinkURLUserInfoKey] as? String) == reminder.deepLinkURLString,
              let trigger = existing.trigger as? UNCalendarNotificationTrigger,
              trigger.repeats == false
        else {
            return false
        }
        return trigger.dateComponents == dateComponents
    }
}
