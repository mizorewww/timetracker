import Foundation

nonisolated extension Sequence {
    /// Sorts by a key read once per element. Reading SwiftData model
    /// properties is costly, so a comparator that reads them in every
    /// comparison dominates sorting a large fetch.
    func sorted<Key>(
        byKey key: (Element) -> Key,
        by areInIncreasingOrder: (Key, Key) -> Bool
    ) -> [Element] {
        map { (key: key($0), element: $0) }
            .sorted { areInIncreasingOrder($0.key, $1.key) }
            .map(\.element)
    }
}

nonisolated extension TimeSegment: RunningTimer {}

extension TimeSegment {
    /// Canonical ledger order key, sorted with `DatedIdentityOrder.oldestFirst`.
    var startOrderKey: (Date, UUID) {
        (startedAt, id)
    }
}

extension TimeSession {
    /// Session list order key, sorted with `DatedIdentityOrder.newestFirst`.
    var startOrderKey: (Date, UUID) {
        (startedAt, id)
    }
}

extension PomodoroRun {
    /// Run list order key, sorted with `DatedIdentityOrder.newestFirst`.
    var creationOrderKey: (Date, UUID) {
        (createdAt, id)
    }
}

extension TaskNode {
    /// Siblings by position, then creation, then identity; sorted with `<`.
    var siblingOrderKey: (Double, Date, UUID) {
        (sortOrder, createdAt, id)
    }
}
