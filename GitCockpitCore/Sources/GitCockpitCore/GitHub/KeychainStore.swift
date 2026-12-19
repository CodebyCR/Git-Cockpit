//
//  KeychainStore.swift
//  GitCockpitCore
//

import Foundation
import Security

/// Minimal wrapper around a single generic-password keychain item.
public struct KeychainStore: Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    /// Shared by the app and the `gitcockpit-mcp` CLI, so the name must not depend on the bundle id.
    public static let gitHubToken = KeychainStore(
        service: "com.CodebyCR.GitCockpit.github",
        account: "access-token"
    )

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard unsafe SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public func save(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery
            query[kSecValueData as String] = data
            return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    public func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

public enum GitHubTokenProvider {
    /// `$GITHUB_TOKEN` (handy for the CLI) or the token the app stored in the keychain.
    public static func current() -> String? {
        if let token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"], !token.isEmpty {
            return token
        }
        return KeychainStore.gitHubToken.read()
    }
}
