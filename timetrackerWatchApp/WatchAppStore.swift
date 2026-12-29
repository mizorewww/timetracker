import Foundation
import Observation
import OSLog
import SwiftUI
import WatchConnectivity

struct WatchBoundaryUndo: Equatable {
    let segmentID: UUID
    let taskID: UUID
    let edge: SegmentBoundaryEdge
    let originalDate: Date
    let newDate: Date
}

@Observable
@MainActor
final class WatchAppStore: NSObject {
    private static let pendingCommandsKey = "watch.pendingCommands"
    private static let lastSnapshotKey = "watch.lastSnapshot"

    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "me.mezorewww.timetracker.watchkitapp",
        category: "WatchConnectivity"
    )

    private let defaults: UserDefaults

    private(set) var baseSnapshot: WatchStateSnapshot = .empty
    private(set) var snapshot: WatchStateSnapshot = .empty
    private(set) var hasReceivedSnapshot = false
    private(set) var pendingCommands: [WatchTimerCommand] = []
    private(set) var isReachable = false
    private(set) var frozenSuggestionTaskIDs: [UUID] = []
    var lastBoundaryEdit: WatchBoundaryUndo?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        loadPersistedState()
    }

    // MARK: - Commands

    func startTask(_ taskID: UUID?, alongside: Bool = false) {
        lastBoundaryEdit = nil
        enqueue(.start(taskID: taskID, alongside: alongside))
    }

    func stopTimer(segmentID: UUID, taskID: UUID) {
        lastBoundaryEdit = nil
        enqueue(.stop(segmentID: segmentID, taskID: taskID))
    }

    func undoStart(segmentID: UUID) {
        lastBoundaryEdit = nil
        enqueue(.undoStart(segmentID: segmentID))
    }

    func moveBoundary(
        segmentID: UUID,
        taskID: UUID,
        edge: SegmentBoundaryEdge,
        originalDate: Date,
        to newDate: Date
    ) {
        enqueue(.moveBoundary(segmentID: segmentID, taskID: taskID, edge: edge, to: newDate))
        lastBoundaryEdit = WatchBoundaryUndo(
            segmentID: segmentID,
            taskID: taskID,
            edge: edge,
            originalDate: originalDate,
            newDate: newDate
        )
    }

    func undoLastBoundaryEdit() {
        guard let edit = lastBoundaryEdit else { return }
        lastBoundaryEdit = nil
        enqueue(.moveBoundary(segmentID: edit.segmentID, taskID: edit.taskID, edge: edit.edge, to: edit.originalDate))
    }

    func setNote(segmentID: UUID, taskID: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }
        lastBoundaryEdit = nil
        enqueue(.setNote(segmentID: segmentID, taskID: taskID, text: trimmed))
    }

    func addInboxItem(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }
        lastBoundaryEdit = nil
        enqueue(.addInboxItem(text: trimmed))
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .active {
            refreshFrozenSuggestions()
        } else {
            lastBoundaryEdit = nil
        }
    }

    func refreshFrozenSuggestions(at now: Date = Date()) {
        let activeTaskIDs = Set(snapshot.activeTimers.map(\.taskID))
        frozenSuggestionTaskIDs = snapshot.suggestionTaskIDs(
            at: now,
            excluding: activeTaskIDs,
            limit: 6
        )
    }

    // MARK: - Connectivity

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        isReachable = session.isReachable
        if let received = WatchConnectivityPayloadCodec.decodeState(from: session.receivedApplicationContext) {
            applyReceivedSnapshot(received)
        }
    }

    private func enqueue(_ action: WatchTimerCommand.Action) {
        let now = Date()
        let command = WatchTimerCommand(id: UUID(), issuedAt: now, action: action)
        pendingCommands.append(command)
        savePendingCommands()
        recomputeSnapshot(at: now)
        syncQueueToPhone()
    }

    private func syncQueueToPhone() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        isReachable = session.isReachable
        guard session.activationState == .activated else { return }

        let payload = WatchConnectivityPayloadCodec.encode(commandQueue: pendingCommands)
        do {
            try session.updateApplicationContext(payload)
        } catch {
            Self.logger.error(
                "Watch updateApplicationContext failed: \(error.localizedDescription, privacy: .private)"
            )
        }

        guard session.isReachable, pendingCommands.isEmpty == false else { return }
        session.sendMessage(payload, replyHandler: nil) { error in
            Self.logger.error(
                "Watch sendMessage failed: \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    private func applyReceivedSnapshot(_ state: WatchStateSnapshot) {
        guard !hasReceivedSnapshot || state.isAtLeastAsRecent(as: baseSnapshot) else { return }
        baseSnapshot = state
        hasReceivedSnapshot = true
        saveBaseSnapshot()

        let processed = Set(state.processedCommandIDs)
        let beforeCount = pendingCommands.count
        pendingCommands.removeAll { processed.contains($0.id) }
        if pendingCommands.count != beforeCount {
            savePendingCommands()
            syncQueueToPhone()
        }

        recomputeSnapshot()
        if frozenSuggestionTaskIDs.isEmpty {
            refreshFrozenSuggestions()
        }
    }

    private func recomputeSnapshot(at now: Date = Date()) {
        snapshot = baseSnapshot.applying(
            pendingCommands,
            now: now,
            unassignedTitle: String(localized: "watch.task.unassigned")
        )
    }

    // MARK: - Persistence

    private func loadPersistedState() {
        if let data = defaults.data(forKey: Self.lastSnapshotKey),
           let decoded = try? JSONDecoder().decode(WatchStateSnapshot.self, from: data)
        {
            baseSnapshot = decoded
            hasReceivedSnapshot = true
        }
        if let data = defaults.data(forKey: Self.pendingCommandsKey),
           let decoded = try? JSONDecoder().decode([WatchTimerCommand].self, from: data)
        {
            pendingCommands = decoded
        }
        recomputeSnapshot()
        if hasReceivedSnapshot {
            refreshFrozenSuggestions()
        }
    }

    private func saveBaseSnapshot() {
        if let data = try? JSONEncoder().encode(baseSnapshot) {
            defaults.set(data, forKey: Self.lastSnapshotKey)
        }
    }

    private func savePendingCommands() {
        if let data = try? JSONEncoder().encode(pendingCommands) {
            defaults.set(data, forKey: Self.pendingCommandsKey)
        }
    }
}

extension WatchAppStore: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let state = activationState == .activated
            ? WatchConnectivityPayloadCodec.decodeState(from: session.receivedApplicationContext)
            : nil
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                Self.logger.error(
                    "Watch session activation failed: \(error.localizedDescription, privacy: .private)"
                )
            }
            isReachable = reachable
            if let state {
                applyReceivedSnapshot(state)
            }
            if activationState == .activated, pendingCommands.isEmpty == false {
                syncQueueToPhone()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            guard let self else { return }
            isReachable = reachable
            if reachable, pendingCommands.isEmpty == false {
                syncQueueToPhone()
            }
        }
    }

    nonisolated func session(
        _: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        guard let state = WatchConnectivityPayloadCodec.decodeState(from: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.applyReceivedSnapshot(state)
        }
    }

    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        guard let state = WatchConnectivityPayloadCodec.decodeState(from: message) else { return }
        Task { @MainActor [weak self] in
            self?.applyReceivedSnapshot(state)
        }
    }
}
