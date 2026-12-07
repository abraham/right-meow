package import Foundation
package import Domain
import Security

package enum KeychainError: Error, Equatable, Sendable {
    case unexpectedStatus(OSStatus)
    case decodingFailed
}

/// Device-only macOS Keychain implementation of `TokenStore` (never synced to iCloud Keychain).
package actor KeychainTokenStore: TokenStore {
    private let service: String
    private let account: String

    package init(
        service: String = "com.abraham.right-meow.auth",
        account: String = "github-oauth-session"
    ) {
        self.service = service
        self.account = account
    }

    package func loadSession() async throws -> AuthSession? {
        assertNotMainThread()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data,
              let session = try? JSONDecoder().decode(AuthSession.self, from: data)
        else {
            throw KeychainError.decodingFailed
        }
        return session
    }

    package func saveSession(_ session: AuthSession) async throws {
        assertNotMainThread()
        let data = try JSONEncoder().encode(session)
        let matchQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var addQuery = matchQuery
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    package func clearSession() async throws {
        assertNotMainThread()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
