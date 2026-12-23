import Foundation

/// Calendar-day, system-clock and time-zone changes as one sequence.
enum SystemClockChanges {
    static func stream() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let names: [Notification.Name] = [
                .NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
            ]
            let tasks = names.map { name in
                Task {
                    for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                        continuation.yield()
                    }
                }
            }
            continuation.onTermination = { _ in tasks.forEach { $0.cancel() } }
        }
    }
}
