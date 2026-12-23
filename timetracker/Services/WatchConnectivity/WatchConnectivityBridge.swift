import Foundation
import OSLog
import WatchConnectivity

nonisolated enum WatchConnectivityDeliveryStatus: Equatable, Sendable {
    case unavailable
    case notActivated
    case notReachable
    case submitted
    case failed(String)
}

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
        let container = AppModelContainerFactory.shared
        guard AppCloudSync.allowsUserWrites else { return }
        SystemActionEffects.apply(container: container, events: [], forcedSinks: [.watch])
    }

    func activateIfSupported() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    @discardableResult
    func updateApplicationContext(
        _ snapshot: WatchStateSnapshot
    ) -> WatchConnectivityDeliveryStatus {
        guard let session else { return .unavailable }
        guard session.activationState == .activated else { return .notActivated }
        do {
            try session.updateApplicationContext(
                WatchConnectivityPayloadCodec.encode(state: snapshot)
            )
            return .submitted
        } catch {
            let message = recordFailure(
                operation: "applicationContext",
                error: error
            )
            return .failed(message)
        }
    }

    @discardableResult
    func sendReachableMessage(
        _ snapshot: WatchStateSnapshot
    ) -> WatchConnectivityDeliveryStatus {
        guard let session else { return .unavailable }
        guard session.isReachable else { return .notReachable }
        session.sendMessage(
            WatchConnectivityPayloadCodec.encode(state: snapshot),
            replyHandler: nil,
            errorHandler: { [weak self] error in
                Task { @MainActor in
                    self?.recordFailure(
                        operation: "reachableMessage",
                        error: error
                    )
                }
            }
        )
        return .submitted
    }

    private func handle(
        _ payload: [String: Any],
        replyHandler: (([String: Any]) -> Void)? = nil
    ) {
        guard let command = WatchConnectivityPayloadCodec.decodeCommand(from: payload) else {
            replyHandler?(["received": false])
            return
        }
        replyHandler?(WatchConnectivityPayloadCodec.encode(result: WatchCommandProcessor.handle(command)))
    }

    @discardableResult
    private func recordFailure(
        operation: String,
        error: Error
    ) -> String {
        let message = error.localizedDescription
        Self.logger.error(
            "WatchConnectivity \(operation, privacy: .public) failed: \(message, privacy: .private)"
        )
        return message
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
        didReceiveMessage message: [String: Any]
    ) {
        Task { @MainActor [weak self] in
            self?.handle(message)
        }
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
