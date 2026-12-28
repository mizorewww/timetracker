import Foundation

/// WatchConnectivity dictionaries carry one JSON-encoded value under a kind
/// tag.
enum WatchConnectivityPayloadCodec {
    private nonisolated static let kindKey = "kind"
    private nonisolated static let valueKey = "value"
    private nonisolated static let commandQueueKind = "commandQueue"
    private nonisolated static let stateKind = "stateSnapshot"

    nonisolated static func encode(commandQueue: [WatchTimerCommand]) -> [String: Any] {
        payload(kind: commandQueueKind, value: commandQueue)
    }

    nonisolated static func encode(state: WatchStateSnapshot) -> [String: Any] {
        payload(kind: stateKind, value: state)
    }

    nonisolated static func decodeCommandQueue(from payload: [String: Any]) -> [WatchTimerCommand]? {
        decode([WatchTimerCommand].self, kind: commandQueueKind, from: payload)
    }

    nonisolated static func decodeState(from payload: [String: Any]) -> WatchStateSnapshot? {
        decode(WatchStateSnapshot.self, kind: stateKind, from: payload)
            .flatMap { $0.isPlausible(at: Date()) ? $0 : nil }
    }

    private nonisolated static func payload(kind: String, value: some Encodable) -> [String: Any] {
        // The value types are plain Codable structs; encoding cannot fail.
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return [kindKey: kind, valueKey: data]
    }

    private nonisolated static func decode<Value: Decodable>(
        _: Value.Type,
        kind: String,
        from payload: [String: Any]
    ) -> Value? {
        guard payload[kindKey] as? String == kind,
              let data = payload[valueKey] as? Data
        else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
}
