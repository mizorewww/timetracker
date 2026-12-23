import Foundation
import Security

/// The API key of this device with the endpoint it was entered for.
struct LLMCredential: Equatable {
    let apiKey: String
    let endpoint: String

    /// The endpoint syncs and the key does not. After another device switches
    /// to a different server, this key must not be sent there.
    func apiKey(for endpoint: String) -> String? {
        let servers = [self.endpoint, endpoint].map { endpoint in
            let url = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
            return [url?.scheme?.lowercased(), url?.host?.lowercased(), url?.port?.description]
        }
        return servers[0] == servers[1] ? apiKey : nil
    }
}

protocol LLMCredentialStoring {
    func readCredential() throws -> LLMCredential?
    /// Nil deletes the stored one.
    func writeCredential(_ credential: LLMCredential?) throws
}

struct KeychainLLMCredentialStore: LLMCredentialStoring {
    static let credentialAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    /// A test host runs with the identity of the installed app and must not
    /// reach the user's key.
    static let defaultService = AppRuntimeEnvironment.isTestHost
        ? "me.mezorewww.timetracker.credentials.testhost"
        : "me.mezorewww.timetracker.credentials"

    private let service: String
    private let account: String

    init(
        service: String = defaultService,
        account: String = "llm-api-key"
    ) {
        self.service = service
        self.account = account
    }

    func readCredential() throws -> LLMCredential? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainCredentialError(status: status)
        }
        guard let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let apiKey = String(data: data, encoding: .utf8)
        else {
            throw KeychainCredentialError.invalidData
        }
        let endpoint = (item[kSecAttrGeneric as String] as? Data).flatMap { String(data: $0, encoding: .utf8) }
        return LLMCredential(apiKey: apiKey, endpoint: endpoint ?? "")
    }

    func writeCredential(_ credential: LLMCredential?) throws {
        guard let credential else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainCredentialError(status: status)
            }
            return
        }

        let values: [String: Any] = [
            kSecValueData as String: Data(credential.apiKey.utf8),
            kSecAttrGeneric as String: Data(credential.endpoint.utf8),
            kSecAttrAccessible as String: Self.credentialAccessibility,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, values as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainCredentialError(status: updateStatus)
        }

        let item = baseQuery.merging(values) { $1 }
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainCredentialError(status: addStatus)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }
}

enum KeychainCredentialError: LocalizedError {
    case invalidData
    case operationFailed(OSStatus)

    init(status: OSStatus) {
        self = .operationFailed(status)
    }

    var errorDescription: String? {
        switch self {
        case .invalidData:
            return String(localized: "error.keychain.invalidData")
        case let .operationFailed(status):
            let message = SecCopyErrorMessageString(status, nil) as String? ??
                String(localized: "error.keychain.unknownFailure")
            return String(
                format: String(localized: "error.keychain.operationFailedFormat"),
                Int64(status),
                message
            )
        }
    }
}
