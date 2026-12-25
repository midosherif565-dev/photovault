import Foundation
#if canImport(Security) && canImport(Darwin)
import Security
#endif

public enum PasscodeStoreError: Error, Equatable {
    case corruptRecord
    case unexpectedStatus(Int32)
    case unreadable
    case writeFailed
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
///
/// The item carries a user-presence access control, so lifting the record out
/// of the Keychain needs the phone unlocked and the person present.
#if canImport(Security) && canImport(Darwin)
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

    private var accessControl: SecAccessControl? {
        #if canImport(Security) && canImport(Darwin)
        return SecAccessControlCreateWithFlags(nil,
                                               kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                               .userPresence,
                                               nil)
        #else
        return nil
        #endif
    }

    public func loadRecord() throws -> PasscodeHasher.Record? {
        #if canImport(Security) && canImport(Darwin)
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
        #else
        return nil
        #endif
    }

    public func saveRecord(_ record: PasscodeHasher.Record?) throws {
        #if canImport(Security) && canImport(Darwin)
        guard let record = record else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw PasscodeStoreError.unexpectedStatus(status)
            }
            return
        }
        let data = try encoder.encode(record)
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        if let control = accessControl {
            attributes[kSecAttrAccessControl as String] = control
            attributes.removeValue(forKey: kSecAttrAccessible as String)
        }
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
        #else
        _ = record
        #endif
    }
}

#endif

/// How many tries were used and how long the keypad stays closed, kept outside
/// the process so closing the app is not a way to get five more guesses.
///
/// The wait is stored as time left, not as a wall-clock deadline: moving the
/// phone's clock used to clear it. On load the time that passed is measured on
/// the monotonic clock, and the wall clock is only used when the monotonic
/// clock says the phone rebooted since the wait was written.
public struct LockAttempts: Codable, Equatable {
    public var failedAttempts: Int
    public var lockoutStage: Int
    public var lockoutRemaining: TimeInterval?
    public var savedAtUptime: TimeInterval?
    public var savedAt: Date?
    /// Only written by older builds, and read so an upgrade keeps the wait.
    public var lockoutUntil: Date?

    public init(failedAttempts: Int = 0, lockoutUntil: Date? = nil, lockoutStage: Int = 0) {
        self.failedAttempts = failedAttempts
        self.lockoutStage = lockoutStage
        self.lockoutUntil = lockoutUntil
        self.lockoutRemaining = lockoutUntil.map { max(0, $0.timeIntervalSinceNow) }
        self.savedAtUptime = nil
        self.savedAt = lockoutUntil == nil ? nil : Date()
    }

    public init(failedAttempts: Int,
                lockoutStage: Int,
                lockoutRemaining: TimeInterval?,
                savedAtUptime: TimeInterval?,
                savedAt: Date?) {
        self.failedAttempts = failedAttempts
        self.lockoutStage = lockoutStage
        self.lockoutRemaining = lockoutRemaining
        self.savedAtUptime = savedAtUptime
        self.savedAt = savedAt
        self.lockoutUntil = nil
    }
}

public protocol LockAttemptStore: AnyObject {
    func loadAttempts() throws -> LockAttempts?
    func saveAttempts(_ attempts: LockAttempts) throws
    func clearAttempts() throws
}

public final class InMemoryAttemptStore: LockAttemptStore {
    private var stored: LockAttempts?
    /// Lets a test make the store behave like a Keychain that cannot be read or
    /// written, which has to fail closed rather than open.
    public var loadError: Error?
    public var saveError: Error?

    public init(_ attempts: LockAttempts? = nil) {
        self.stored = attempts
    }

    public func loadAttempts() throws -> LockAttempts? {
        if let loadError = loadError { throw loadError }
        return stored
    }

    public func saveAttempts(_ attempts: LockAttempts) throws {
        if let saveError = saveError { throw saveError }
        self.stored = attempts
    }

    public func clearAttempts() throws {
        if let saveError = saveError { throw saveError }
        stored = nil
    }
}

#if canImport(Security) && canImport(Darwin)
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

    public func loadAttempts() throws -> LockAttempts? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PasscodeStoreError.unexpectedStatus(status) }
        guard let data = item as? Data else { throw PasscodeStoreError.corruptRecord }
        do {
            return try decoder.decode(LockAttempts.self, from: data)
        } catch {
            throw PasscodeStoreError.corruptRecord
        }
    }

    public func saveAttempts(_ attempts: LockAttempts) throws {
        let data = try encoder.encode(attempts)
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

    public func clearAttempts() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PasscodeStoreError.unexpectedStatus(status)
        }
    }
}
#endif
