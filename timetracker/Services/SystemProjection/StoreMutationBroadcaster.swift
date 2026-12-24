import Foundation

/// Tells the open store about a write that did not go through it: a Shortcut,
/// the Watch or a widget. Persistent history and CloudKit remain the
/// cross-process convergence path.
@MainActor
enum StoreMutationBroadcaster {
    static let notification = Notification.Name(
        "\(AppIdentity.bundleIdentifier).storeMutationCommitted"
    )
    private static let eventsUserInfoKey = "events"

    static func publish(events: Set<StoreDomainEvent>) {
        NotificationCenter.default.post(name: notification, object: nil, userInfo: [eventsUserInfoKey: events])
    }

    static func events(from notification: Notification) -> Set<StoreDomainEvent>? {
        notification.userInfo?[eventsUserInfoKey] as? Set<StoreDomainEvent>
    }
}
