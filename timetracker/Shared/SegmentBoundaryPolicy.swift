import Foundation

nonisolated enum SegmentBoundaryEdge: String, Codable, Equatable, Sendable {
    case start
    case end
}

/// Value snapshot of a segment's interval used to compute allowed boundary edits.
nonisolated struct SegmentBoundaryItem: Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date?
}

/// Pure boundary rules shared by `moveBoundary` and UI previews.
nonisolated enum SegmentBoundaryPolicy {
    static let minimumDuration: TimeInterval = 1

    /// Returns the allowed closed range for moving `edge` of `target` among
    /// visible `segments` at `now`, keeping every affected segment at least
    /// `minimumDuration` long. Returns `nil` if the edge cannot be moved.
    static func allowedRange(
        for target: SegmentBoundaryItem,
        edge: SegmentBoundaryEdge,
        among segments: [SegmentBoundaryItem],
        now: Date
    ) -> ClosedRange<Date>? {
        let others = segments.filter { $0.id != target.id }
        let lower: Date
        let upper: Date
        switch edge {
        case .start:
            let boundary = target.startedAt
            let adjacent = others.filter { $0.endedAt == boundary }
            if let earliest = adjacent.map(\.startedAt).max() {
                lower = earliest.addingTimeInterval(minimumDuration)
            } else if let prevEnd = others.compactMap(\.endedAt).filter({ $0 < boundary }).max() {
                lower = prevEnd
            } else {
                lower = .distantPast
            }
            upper = min(target.endedAt ?? now, now).addingTimeInterval(-minimumDuration)

        case .end:
            guard let boundary = target.endedAt else { return nil }
            let adjacent = others.filter { $0.startedAt == boundary }
            lower = target.startedAt.addingTimeInterval(minimumDuration)
            if let latest = adjacent.map({ min($0.endedAt ?? now, now) }).min() {
                upper = latest.addingTimeInterval(-minimumDuration)
            } else if let nextStart = others.map(\.startedAt).filter({ $0 > boundary }).min() {
                upper = min(nextStart, now)
            } else {
                upper = now
            }
        }
        guard lower <= upper else { return nil }
        return lower ... upper
    }

    /// Segments whose abutting boundary equals `target`'s `edge` and moves with it.
    static func adjacentIDs(
        for target: SegmentBoundaryItem,
        edge: SegmentBoundaryEdge,
        among segments: [SegmentBoundaryItem]
    ) -> [UUID] {
        let others = segments.filter { $0.id != target.id }
        switch edge {
        case .start:
            return others.filter { $0.endedAt == target.startedAt }.map(\.id)
        case .end:
            guard let end = target.endedAt else { return [] }
            return others.filter { $0.startedAt == end }.map(\.id)
        }
    }
}
