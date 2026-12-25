import Foundation
import CryptoKit
#if canImport(Security) && canImport(Darwin)
import Security
#endif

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
    case accessControlUnavailable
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

/// The master key as it is stored: wrapped by a key derived from the passcode.
///
/// A raw master key in the Keychain is readable by anything running as the app
/// while the phone is unlocked, so a jailbroken phone or a debugging tool could
/// decrypt every photo without ever knowing the passcode. What is stored here is
/// useless without the passcode: the key that unwraps it is derived from the
/// passcode with PBKDF2-HMAC-SHA256 over a per-vault salt.
public struct WrappedKeyEnvelope: Codable, Equatable {
    public var version: Int
    public var salt: Data
    public var iterations: Int
    public var wrapped: Data

    public static let currentVersion = 1
    public static let defaultIterations = 600_000
    public static let saltLength = 32

    public init(version: Int = WrappedKeyEnvelope.currentVersion,
                salt: Data,
                iterations: Int = WrappedKeyEnvelope.defaultIterations,
                wrapped: Data) {
        self.version = version
        self.salt = salt
        self.iterations = iterations
        self.wrapped = wrapped
    }
}

public protocol WrappedKeyStore: AnyObject {
    func loadEnvelope() throws -> WrappedKeyEnvelope?
    func saveEnvelope(_ envelope: WrappedKeyEnvelope) throws
    func deleteEnvelope() throws
}

public final class InMemoryWrappedKeyStore: WrappedKeyStore {
    public private(set) var envelope: WrappedKeyEnvelope?

    public init(envelope: WrappedKeyEnvelope? = nil) {
        self.envelope = envelope
    }

    public func loadEnvelope() throws -> WrappedKeyEnvelope? { envelope }

    public func saveEnvelope(_ envelope: WrappedKeyEnvelope) throws { self.envelope = envelope }

    public func deleteEnvelope() throws { envelope = nil }
}

/// A second copy of the master key, for Face ID only.
///
/// The wrapped key needs the passcode, which Face ID does not have. This copy is
/// therefore the raw key, but behind a user-presence access control: reading it
/// costs a successful Face ID (or the device passcode), so it is not something a
/// tool running as the app can lift while the phone merely sits unlocked. It is
/// written only when the person turns Face ID on, and deleted when they turn it
/// off.
public protocol BiometricKeyStore: AnyObject {
    func loadBiometricKey() throws -> SymmetricKey?
    func saveBiometricKey(_ key: SymmetricKey) throws
    func deleteBiometricKey() throws
}

public final class InMemoryBiometricKeyStore: BiometricKeyStore {
    private var stored: Data?

    public init() {}

    public func loadBiometricKey() throws -> SymmetricKey? {
        guard let stored = stored else { return nil }
        return SymmetricKey(data: stored)
    }

    public func saveBiometricKey(_ key: SymmetricKey) throws {
        stored = key.withUnsafeBytes { Data($0) }
    }

    public func deleteBiometricKey() throws {
        stored = nil
    }
}

#if canImport(Security) && canImport(Darwin)
/// The old shape of the key store, kept so a vault made before the wrapping
/// existed still opens. New vaults never write here.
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
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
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
        // An access control cannot be changed on an existing item: a slot
        // written under the old flag has to be replaced, not updated.
        if updateStatus != errSecItemNotFound {
            SecItemDelete(baseQuery as CFDictionary)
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

/// The wrapped master key in the Keychain.
///
/// It used to be behind a `.userPresence` access control. The envelope is
/// already sealed under a key derived from the passcode, so the control added
/// no strength; it added a second Face ID prompt on the passcode path, and a
/// cancelled prompt made a correct passcode fail to open the vault.
public final class KeychainWrappedKeyStore: WrappedKeyStore {
    private let service: String
    private let account: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(service: String = "com.mohamed.photovault.keys", account: String = "master.wrapped.v2") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private var legacyQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "master.wrapped"
        ]
    }

    /// Sealed under the passcode-derived key, so the item itself needs no
    /// access control. The `.userPresence` control it used to carry meant the
    /// passcode path asked for Face ID as well, and a cancelled prompt failed a
    /// correct passcode.
    private var plainAttributes: [String: Any] {
        [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    }

    public func loadEnvelope() throws -> WrappedKeyEnvelope? {
        if let data = try readData(baseQuery) { return try decode(data) }
        guard let legacy = try readData(legacyQuery) else { return nil }
        let envelope = try decode(legacy)
        migrate(legacyData: legacy)
        return envelope
    }

    public func saveEnvelope(_ envelope: WrappedKeyEnvelope) throws {
        let data = try encoder.encode(envelope)
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary,
                                         [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeyStoreError.unexpectedStatus(updateStatus)
        }
        var addQuery = baseQuery
        addQuery.merge(plainAttributes) { _, new in new }
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeyStoreError.unexpectedStatus(addStatus)
        }
    }

    public func deleteEnvelope() throws {
        for query in [baseQuery, legacyQuery] {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeyStoreError.unexpectedStatus(status)
            }
        }
    }

    private func readData(_ base: [String: Any]) throws -> Data? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
        guard let data = item as? Data else { throw KeyStoreError.writeVerificationFailed }
        return data
    }

    private func decode(_ data: Data) throws -> WrappedKeyEnvelope {
        do {
            return try decoder.decode(WrappedKeyEnvelope.self, from: data)
        } catch {
            throw KeyStoreError.writeVerificationFailed
        }
    }

    private func migrate(legacyData: Data) {
        var addQuery = baseQuery
        addQuery.merge(plainAttributes) { _, new in new }
        addQuery[kSecValueData as String] = legacyData
        guard SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess else { return }
        SecItemDelete(legacyQuery as CFDictionary)
    }
}

#endif

#if canImport(Security) && canImport(Darwin)
public final class KeychainBiometricKeyStore: BiometricKeyStore {
    private let service: String
    private let account: String

    public init(service: String = "com.mohamed.photovault.keys", account: String = "master.biometric") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    /// `.biometryCurrentSet`, not `.userPresence`: the item is invalidated when
    /// a finger is added or the face is enrolled again, so someone who knows the
    /// device passcode and enrols their own face kills this slot instead of
    /// opening it. The vault passcode remains the fallback, which is why this
    /// can never lock the owner out of his own photos.
    private var accessControl: SecAccessControl? {
        SecAccessControlCreateWithFlags(nil,
                                        kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                        .biometryCurrentSet,
                                        nil)
    }

    public func loadBiometricKey() throws -> SymmetricKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
        guard let data = item as? Data, !data.isEmpty else { throw KeyStoreError.writeVerificationFailed }
        return SymmetricKey(data: data)
    }

    public func saveBiometricKey(_ key: SymmetricKey) throws {
        let data = key.withUnsafeBytes { Data($0) }
        var attributes: [String: Any] = [kSecValueData as String: data]
        // Never fall back to no access control: that would store the key with
        // no Face ID gate and still report success.
        guard let control = accessControl else { throw KeyStoreError.accessControlUnavailable }
        attributes[kSecAttrAccessControl as String] = control
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        // An access control cannot be changed on an existing item: a slot
        // written under the old flag has to be replaced, not updated.
        if updateStatus != errSecItemNotFound {
            SecItemDelete(baseQuery as CFDictionary)
        }
        var addQuery = baseQuery
        addQuery.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeyStoreError.unexpectedStatus(addStatus) }
    }

    public func deleteBiometricKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.unexpectedStatus(status)
        }
    }
}
#endif

/// Holds the one master key the vault encrypts with. It will not invent a key
/// when the caller says the vault already holds something: a fresh key against
/// an existing vault leaves every photo unreadable.
public final class VaultKeyring {
    private let store: KeyStore
    private let wrappedStore: WrappedKeyStore?
    private let cipher = VaultCipher()

    /// How many PBKDF2 rounds turn the passcode into the key-encryption key.
    public var wrapIterations: Int = WrappedKeyEnvelope.defaultIterations

    private let biometricStore: BiometricKeyStore?

    public init(store: KeyStore, wrapped: WrappedKeyStore? = nil, biometric: BiometricKeyStore? = nil) {
        self.store = store
        self.wrappedStore = wrapped
        self.biometricStore = biometric
    }

    /// The Face ID copy. Turning Face ID on keeps the vault openable without
    /// typing, so it is written then and removed when it is turned off.
    public func saveBiometricCopy(_ key: SymmetricKey) throws {
        try biometricStore?.saveBiometricKey(key)
    }

    public func loadBiometricCopy() throws -> SymmetricKey? {
        try biometricStore?.loadBiometricKey()
    }

    public func deleteBiometricCopy() throws {
        try biometricStore?.deleteBiometricKey()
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

    // MARK: - Wrapped key

    /// True when this vault has a wrapped master key on the phone.
    public func hasWrappedKey() throws -> Bool {
        guard let wrappedStore = wrappedStore else { return false }
        return try wrappedStore.loadEnvelope() != nil
    }

    /// A brand new master key, wrapped with this passcode and stored. Used only
    /// when the vault is genuinely empty: creating one over an existing library
    /// makes every photo in it unreadable.
    @discardableResult
    public func createWrappedKey(passcode: String) throws -> SymmetricKey {
        guard let wrappedStore = wrappedStore else {
            throw KeyStoreError.writeVerificationFailed
        }
        let key = VaultCipher.randomKey()
        try wrappedStore.saveEnvelope(try wrap(key, passcode: passcode))
        return key
    }

    /// The master key, or nil when the passcode does not open it. A wrong
    /// passcode and a damaged record are the same answer here on purpose: both
    /// mean "this key is not available", and the caller must not guess which.
    public func unwrapKey(passcode: String) throws -> SymmetricKey? {
        guard let wrappedStore = wrappedStore, let envelope = try wrappedStore.loadEnvelope() else {
            return nil
        }
        let kek = SymmetricKey(data: PasscodeHasher.pbkdf2(password: Data(passcode.utf8),
                                                          salt: envelope.salt,
                                                          iterations: envelope.iterations,
                                                          keyLength: 32))
        let aad = Data("photovault.masterkey.v1".utf8)
        guard let plaintext = try? cipher.open(envelope.wrapped, using: kek, authenticating: aad) else {
            return nil
        }
        guard plaintext.count == 32 else { return nil }
        return SymmetricKey(data: plaintext)
    }

    /// Re-wraps an existing master key under a new passcode, so changing the
    /// passcode does not lock the person out of their own vault.
    public func rewrapKey(_ key: SymmetricKey, passcode: String) throws {
        guard let wrappedStore = wrappedStore else {
            throw KeyStoreError.writeVerificationFailed
        }
        try wrappedStore.saveEnvelope(try wrap(key, passcode: passcode))
    }

    /// Unwraps an envelope the caller already has, which is what a copy on disk
    /// is. Same maths as unwrapKey, no store involved.
    public func unwrap(envelope: WrappedKeyEnvelope, passcode: String) throws -> SymmetricKey? {
        let kek = SymmetricKey(data: PasscodeHasher.pbkdf2(password: Data(passcode.utf8),
                                                          salt: envelope.salt,
                                                          iterations: envelope.iterations,
                                                          keyLength: 32))
        let aad = Data("photovault.masterkey.v1".utf8)
        guard let plaintext = try? cipher.open(envelope.wrapped, using: kek, authenticating: aad) else {
            return nil
        }
        guard plaintext.count == 32 else { return nil }
        return SymmetricKey(data: plaintext)
    }

    /// Builds the envelope for a passcode without storing it, so a passcode
    /// change can stage the new one before anything is committed.
    public func wrapEnvelope(_ key: SymmetricKey, passcode: String) throws -> WrappedKeyEnvelope {
        try wrap(key, passcode: passcode)
    }

    public func deleteWrappedKey() throws {
        try wrappedStore?.deleteEnvelope()
    }

    private func wrap(_ key: SymmetricKey, passcode: String) throws -> WrappedKeyEnvelope {
        let salt = PasscodeHasher.randomSalt()
        let kek = SymmetricKey(data: PasscodeHasher.pbkdf2(password: Data(passcode.utf8),
                                                          salt: salt,
                                                          iterations: wrapIterations,
                                                          keyLength: 32))
        let aad = Data("photovault.masterkey.v1".utf8)
        let wrapped = try cipher.seal(key.withUnsafeBytes { Data($0) }, using: kek, authenticating: aad)
        return WrappedKeyEnvelope(salt: salt, iterations: wrapIterations, wrapped: wrapped)
    }
}
