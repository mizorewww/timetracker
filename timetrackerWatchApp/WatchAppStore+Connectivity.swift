import Foundation
import OSLog
import WatchConnectivity

extension WatchAppStore {
    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        applyPayload(session.receivedApplicationContext)
        isReachable = session.isReachable
    }

    /// Sends a command as a direct message when the iPhone is reachable; an
    /// unreachable command stays pending until reachability returns or it
    /// times out.
    func transmit(_ command: WatchTimerCommand) {
        let payload = WatchConnectivityPayloadCodec.encode(command: command)
        let session = WCSession.default
        isReachable = session.isReachable

        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(payload) { [weak self] reply in
            Task { @MainActor in
                guard let self else { return }
                self.isReachable = true
                self.hasConnectivityError = false
                self.applyPayload(reply)
            }
        } errorHandler: { [weak self] error in
            Task { @MainActor in
                self?.recordConnectivityError(error)
            }
        }
    }

    func applyPayload(_ payload: [String: Any]) {
        if let result = WatchConnectivityPayloadCodec.decodeCommandResult(from: payload) {
            applyCommandResult(result)
            return
        }
        if let state = WatchConnectivityPayloadCodec.decodeState(from: payload) {
            applyState(state)
        }
    }

    func applyCommandResult(_ result: WatchCommandResult) {
        guard commandQueue.resolve(result) != nil else { return }
        confirmationTasks[result.commandID]?.cancel()
        confirmationTasks[result.commandID] = nil
        hasConnectivityError = false
    }

    func applyState(_ state: WatchStateSnapshot) {
        guard !hasReceivedSnapshot || state.isAtLeastAsRecent(as: snapshot) else { return }
        snapshot = state
        hasReceivedSnapshot = true
        hasConnectivityError = false
    }

    func resumePendingCommands() {
        for command in pendingCommands {
            transmit(command)
        }
    }

    func recordConnectivityError(_ error: Error) {
        hasConnectivityError = true
        Self.logger.error(
            "Watch connectivity failed: \(error.localizedDescription, privacy: .private)"
        )
    }
}
