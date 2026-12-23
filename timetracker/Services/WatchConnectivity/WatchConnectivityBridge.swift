import Foundation
import OSLog
import WatchConnectivity

/// Process-wide WatchConnectivity session owner.
///
/// Commands arrive as direct messages; the result goes back in the reply.
@MainActor
final class WatchConnectivityBridge: NSObject {
    static let shared = WatchConnectivityBridge()

    private static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "WatchConnectivity"
    )

    private let session: WCSession?

    init(session: WCSession? = WCSession.isSupported() ? .default : nil) {
        self.session = session
        super.init()
    }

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

    private func handle(
        _ payload: [String: Any],
        replyHandler: ([String: Any]) -> Void
    ) {
        guard let command = WatchConnectivityPayloadCodec.decodeCommand(from: payload) else {
            replyHandler(["received": false])
            return
        }
        replyHandler(WatchConnectivityPayloadCodec.encode(result: WatchCommandProcessor.handle(command)))
    }

    private func recordFailure(operation: String, error: Error) {
        Self.logger.error(
            "WatchConnectivity \(operation, privacy: .public) failed: \(error.localizedDescription, privacy: .private)"
        )
    }
}

extension WatchConnectivityBridge: WCSessionDelegate {
    nonisolated func session(
        _: WCSession,
        activationDidCompleteWith state: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            if let error {
                self?.recordFailure(operation: "activation", error: error)
            } else if state == .activated {
                self?.sendCurrentState()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(
        _: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.handle(message, replyHandler: replyHandler)
        }
    }
}
