import Foundation

/// Synced preferences are stored as JSON text, one record per key.
nonisolated enum PreferenceJSON {
    static func encode(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }

    /// `defaultValue` for a value an unknown app version wrote.
    static func decode<Value: Decodable>(from json: String, default defaultValue: Value) -> Value {
        (try? JSONDecoder().decode(Value.self, from: Data(json.utf8))) ?? defaultValue
    }
}
