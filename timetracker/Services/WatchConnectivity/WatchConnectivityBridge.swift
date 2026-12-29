import Foundation
import OSLog
import WatchConnectivity

/// Process-wide WatchConnectivity session owner.
///
/// The Watch sends its unacknowledged command queue via applicationContext
/// (and sendMessage when reachable); the iPhone processes it and pushes back
/// the latest state snapshot carrying the processed command IDs.
@MainActor
final class WatchConnectivityBridge: NSObject {
    static let shared = WatchConnectivityBridge()

    private static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "WatchConnectivity"
    )

    private let session: WCSession? = WCSession.isSupported() ? .default : nil

    /// What changed before the session was active could not be sent.
    private func sendCurrentState() {
        guard AppCloudSync.allowsUserWrites else { return }
        SystemActionEffects.apply(events: [], forcedSinks: [.watch])
    }

    func activateIfSupported() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    /// Leaves the newest state for the Watch app, which gets it at once while it
    /// is open. Does nothing on a device that cannot have a Watch.
    func send(_ snapshot: WatchStateSnapshot) throws {
        guard let session else { return }
        guard session.activationState == .activated else { throw WCError(.sessionNotActivated) }
        let payload = WatchConnectivityPayloadCodec.encode(state: snapshot)
        try session.updateApplicationContext(payload)
        guard session.isReachable else { return }
        session.sendMessage(payload, replyHandler: nil) { [weak self] error in
            Task { @MainActor in
                self?.recordFailure(operation: "reachableMessage", error: error)
            }
        }
    }

    @discardableResult
    private func handleIncoming(_ commands: [WatchTimerCommand]) -> Bool {
        guard commands.isEmpty == false else { return false }
        WatchCommandProcessor.handle(commands)
        return true
    }

    private func recordFailure(operation: String, error: Error) {
        Self.logger.error(
            "WatchConnectivity \(operation, privacy: .public) failed: \(error.localizedDescription, privacy: .private)"
        )
    }
}

extension WatchConnectivityBridge: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith state: WCSessionActivationState,
        error: Error?
    ) {
        let commands = state == .activated
            ? WatchConnectivityPayloadCodec.decodeCommandQueue(from: session.receivedApplicationContext) ?? []
            : []
        Task { @MainActor [weak self] in
            if let error {
                self?.recordFailure(operation: "activation", error: error)
            } else if state == .activated {
                if self?.handleIncoming(commands) == false {
                    self?.sendCurrentState()
                }
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(
        _: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        let commands = WatchConnectivityPayloadCodec.decodeCommandQueue(from: applicationContext) ?? []
        Task { @MainActor [weak self] in
            self?.handleIncoming(commands)
        }
    }

    nonisolated func session(
        _: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        let commands = WatchConnectivityPayloadCodec.decodeCommandQueue(from: message) ?? []
        Task { @MainActor [weak self] in
            self?.handleIncoming(commands)
        }
    }
}
