import Foundation
import Security

public enum PasscodeStoreError: Error, Equatable {
    case corruptRecord
    case unexpectedStatus(Int32)
}

public protocol PasscodeRecordStore: AnyObject {
    func loadRecord() throws -> PasscodeHasher.Record?
    func saveRecord(_ record: PasscodeHasher.Record?) throws
}

public final class InMemoryPasscodeRecordStore: PasscodeRecordStore {
    public private(set) var record: PasscodeHasher.Record?

    public init(record: PasscodeHasher.Record? = nil) {
        self.record = record
    }

    public func loadRecord() throws -> PasscodeHasher.Record? { record }

    public func saveRecord(_ record: PasscodeHasher.Record?) throws { self.record = record }
}

/// The passcode record in the Keychain, marked to stay on this device.
///
/// Two rules matter here. A record that exists but cannot be decoded is an
/// error, never "there is no passcode yet": otherwise a bad read would invite
/// anyone to set a new one and walk into the vault. And a save updates the
/// existing item instead of deleting it first, so a failed write cannot throw
/// the passcode away.
public final class KeychainPasscodeStore: PasscodeRecordStore {
    private let service: String
    private let account: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(service: String = "com.mohamed.photovault.passcode", account: String = "record") {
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

    public func loadRecord() throws -> PasscodeHasher.Record? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PasscodeStoreError.unexpectedStatus(status) }
        guard let data = item as? Data else { throw PasscodeStoreError.corruptRecord }
        do {
            return try decoder.decode(PasscodeHasher.Record.self, from: data)
        } catch {
            throw PasscodeStoreError.corruptRecord
        }
    }

    public func saveRecord(_ record: PasscodeHasher.Record?) throws {
        guard let record = record else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw PasscodeStoreError.unexpectedStatus(status)
            }
            return
        }
        let data = try encoder.encode(record)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw PasscodeStoreError.unexpectedStatus(updateStatus)
        }
        var addQuery = baseQuery
        addQuery.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw PasscodeStoreError.unexpectedStatus(addStatus)
        }
    }
}

/// How many tries were used and until when the keypad is closed, kept outside
/// the process so closing the app is not a way to get five more guesses.
public struct LockAttempts: Codable, Equatable {
    public var failedAttempts: Int
    public var lockoutUntil: Date?
    public var lockoutStage: Int

    public init(failedAttempts: Int = 0, lockoutUntil: Date? = nil, lockoutStage: Int = 0) {
        self.failedAttempts = failedAttempts
        self.lockoutUntil = lockoutUntil
        self.lockoutStage = lockoutStage
    }
}

public protocol LockAttemptStore: AnyObject {
    func loadAttempts() -> LockAttempts?
    func saveAttempts(_ attempts: LockAttempts)
    func clearAttempts()
}

public final class InMemoryAttemptStore: LockAttemptStore {
    private var stored: LockAttempts?

    public init(_ attempts: LockAttempts? = nil) {
        self.stored = attempts
    }

    public func loadAttempts() -> LockAttempts? { stored }

    public func saveAttempts(_ attempts: LockAttempts) { stored = attempts }

    public func clearAttempts() { stored = nil }
}

public final class KeychainAttemptStore: LockAttemptStore {
    private let service: String
    private let account: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(service: String = "com.mohamed.photovault.attempts", account: String = "state") {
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

    public func loadAttempts() -> LockAttempts? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? decoder.decode(LockAttempts.self, from: data)
    }

    public func saveAttempts(_ attempts: LockAttempts) {
        guard let data = try? encoder.encode(attempts) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { return }
        var addQuery = baseQuery
        addQuery.merge(attributes) { _, new in new }
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    public func clearAttempts() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
