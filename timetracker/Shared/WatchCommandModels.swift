import Foundation

nonisolated struct WatchTimerCommand: Codable, Equatable, Identifiable, Sendable {
    enum Action: Codable, Equatable, Sendable {
        case start(taskID: UUID?, alongside: Bool)
        case stop(segmentID: UUID)
        case goBack
        case moveBoundary(segmentID: UUID, edge: SegmentBoundaryEdge, to: Date)
        case setNote(segmentID: UUID, text: String)
        case addInboxItem(text: String)
    }

    var id: UUID
    var issuedAt: Date
    var action: Action
}
