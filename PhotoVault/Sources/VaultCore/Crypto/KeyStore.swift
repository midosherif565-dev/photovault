import Foundation
import CryptoKit
import Security

/// Where the vault's master key lives. The app keeps it in the Keychain; the
/// tests keep it in memory so they never depend on device state.
public protocol KeyStore: AnyObject {
    func loadKey() throws -> SymmetricKey?
    func saveKey(_ key: SymmetricKey) throws
    func deleteKey() throws
}

public enum KeyStoreError: Error, Equatable {
    case unexpectedStatus(Int32)
    case writeVerificationFailed
}

public final class InMemoryKeyStore: KeyStore {
    private var stored: Data?

    public init(seed: Data? = nil) {
        self.stored = seed
    }

    public func loadKey() throws -> SymmetricKey? {
        guard let stored = stored, !stored.isEmpty else { return nil }
        return SymmetricKey(data: stored)
    }

    public func saveKey(_ key: SymmetricKey) throws {
        stored = key.withUnsafeBytes { Data($0) }
    }

    public func deleteKey() throws {
        stored = nil
    }
}

/// The master key, in the Keychain, on this device only.
///
/// The old version deleted the existing item and then added the new one, which
/// loses the key for good if the add fails. This one updates in place and only
/// adds when there is nothing to update, and it never deletes anything before
/// the replacement is safely stored.
public final class KeychainKeyStore: KeyStore {
    private let service: String
    private let account: String

    public init(service: String = "com.mohamed.photovault.keys", account: String = "master") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    public func loadKey() throws -> SymmetricKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
        guard let data = item as? Data, !data.isEmpty else {
            throw KeyStoreError.writeVerificationFailed
        }
        return SymmetricKey(data: data)
    }

    public func saveKey(_ key: SymmetricKey) throws {
        let data = key.withUnsafeBytes { Data($0) }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeyStoreError.unexpectedStatus(updateStatus)
        }
        var addQuery = baseQuery
        addQuery.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeyStoreError.unexpectedStatus(addStatus)
        }
    }

    public func deleteKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.unexpectedStatus(status)
        }
    }
}

/// Holds the one master key the vault encrypts with. It will not invent a key
/// when the caller says the vault already holds something: a fresh key against
/// an existing vault leaves every photo unreadable.
public final class VaultKeyring {
    private let store: KeyStore

    public init(store: KeyStore) {
        self.store = store
    }

    public func masterKey(createIfMissing: Bool = true) throws -> SymmetricKey? {
        if let existing = try store.loadKey() {
            return existing
        }
        guard createIfMissing else { return nil }
        let key = VaultCipher.randomKey()
        try store.saveKey(key)
        return key
    }

    public func destroyKey() throws {
        try store.deleteKey()
    }
}
