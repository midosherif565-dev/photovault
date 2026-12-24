import Foundation

public enum PasscodeRule {
    public static let requiredDigits = 6

    public static func isValid(_ passcode: String) -> Bool {
        guard passcode.count == requiredDigits else { return false }
        return passcode.allSatisfy { "0123456789".contains($0) }
    }
}

public enum LockError: Error, Equatable {
    case weakPasscode
    case wrongCurrentPasscode
    case cannotStorePasscode
}

/// The lock in front of the vault: whether a passcode is set, whether the app
/// is open, how many tries are left, and when the keypad opens again.
///
/// Two things here are deliberately not just in memory. The failed attempt
/// count and the lockout deadline are written to a store outside the process,
/// so killing the app is not a way to get five fresh guesses; and the wait
/// grows with each lockout: a minute, five, fifteen, an hour.
public final class LockController {

    public enum State: Equatable {
        case needsPasscode
        case locked
        case unlocked
    }

    public enum UnlockResult: Equatable {
        case success
        case wrongPasscode(remainingAttempts: Int)
        case lockedOut(until: Date)
        case notConfigured
        case unavailable
    }

    public static let escalation: [TimeInterval] = [60, 300, 900, 3600]

    public private(set) var state: State
    public private(set) var failedAttempts: Int = 0
    public private(set) var lockoutUntil: Date?
    public private(set) var lockoutStage: Int = 0
    public private(set) var biometricsEnabled: Bool = false
    /// Set when the stored passcode record exists but cannot be read. The vault
    /// stays shut instead of falling back to "choose a new passcode".
    public private(set) var recordError: Error?

    public var maxFailedAttempts: Int = 5
    public var iterations: Int

    private let store: PasscodeRecordStore
    private let attemptStore: LockAttemptStore
    private let now: () -> Date
    private var record: PasscodeHasher.Record?
    private var backgroundedAt: Date?
    private let mutex = NSRecursiveLock()

    public init(store: PasscodeRecordStore,
                attempts: LockAttemptStore = InMemoryAttemptStore(),
                now: @escaping () -> Date = Date.init,
                iterations: Int = PasscodeHasher.defaultIterations) {
        self.store = store
        self.attemptStore = attempts
        self.now = now
        self.iterations = iterations

        var loadedRecord: PasscodeHasher.Record?
        var loadError: Error?
        do {
            loadedRecord = try store.loadRecord()
        } catch {
            loadError = error
        }
        self.record = loadedRecord
        self.recordError = loadError
        if let saved = attempts.loadAttempts() {
            self.failedAttempts = saved.failedAttempts
            self.lockoutUntil = saved.lockoutUntil
            self.lockoutStage = saved.lockoutStage
        }
        if loadedRecord == nil && loadError == nil {
            self.state = .needsPasscode
        } else {
            self.state = .locked
        }
    }

    public var hasPasscode: Bool {
        mutex.lock()
        defer { mutex.unlock() }
        return record != nil || recordError != nil
    }

    public var isUnavailable: Bool {
        mutex.lock()
        defer { mutex.unlock() }
        return recordError != nil
    }

    // MARK: - Setting and changing

    public func setPasscode(_ passcode: String) throws {
        guard PasscodeRule.isValid(passcode) else { throw LockError.weakPasscode }
        let fresh = try PasscodeHasher.makeRecord(passcode: passcode, iterations: iterations)
        mutex.lock()
        defer { mutex.unlock() }
        do {
            try store.saveRecord(fresh)
        } catch {
            throw LockError.cannotStorePasscode
        }
        record = fresh
        recordError = nil
        clearAttemptsLocked()
        state = .unlocked
    }

    public func changePasscode(current: String, new: String) throws {
        guard case .success = unlock(passcode: current) else {
            throw LockError.wrongCurrentPasscode
        }
        try setPasscode(new)
    }

    public func removePasscode(current: String) throws {
        guard case .success = unlock(passcode: current) else {
            throw LockError.wrongCurrentPasscode
        }
        mutex.lock()
        defer { mutex.unlock() }
        do {
            try store.saveRecord(nil)
        } catch {
            throw LockError.cannotStorePasscode
        }
        record = nil
        recordError = nil
        clearAttemptsLocked()
        state = .needsPasscode
    }

    // MARK: - Unlocking

    public func unlock(passcode: String) -> UnlockResult {
        mutex.lock()
        defer { mutex.unlock() }

        guard recordError == nil else { return .unavailable }
        guard let record = record else { return .notConfigured }

        if let until = lockoutUntil {
            if now() < until { return .lockedOut(until: until) }
            lockoutUntil = nil
        }

        if PasscodeHasher.verify(passcode: passcode, record: record) {
            clearAttemptsLocked()
            state = .unlocked
            return .success
        }

        failedAttempts += 1
        if failedAttempts >= maxFailedAttempts {
            let wait = LockController.escalation[min(lockoutStage, LockController.escalation.count - 1)]
            let until = now().addingTimeInterval(wait)
            lockoutUntil = until
            lockoutStage += 1
            failedAttempts = 0
            state = .locked
            persistAttemptsLocked()
            return .lockedOut(until: until)
        }
        state = .locked
        persistAttemptsLocked()
        return .wrongPasscode(remainingAttempts: maxFailedAttempts - failedAttempts)
    }

    public func lockoutRemainingSeconds() -> Int {
        mutex.lock()
        defer { mutex.unlock() }
        guard let until = lockoutUntil else { return 0 }
        return max(0, Int(until.timeIntervalSince(now()).rounded(.up)))
    }

    public func lock() {
        mutex.lock()
        defer { mutex.unlock() }
        state = hasPasscodeLocked ? .locked : .needsPasscode
    }

    /// A successful Face ID check clears the wait as well as the try count: the
    /// person in front of the phone has already proved who they are.
    public func unlockAfterBiometricSuccess() {
        mutex.lock()
        defer { mutex.unlock() }
        guard biometricsEnabled, hasPasscodeLocked else { return }
        clearAttemptsLocked()
        state = .unlocked
    }

    public func setBiometricsEnabled(_ enabled: Bool) {
        mutex.lock()
        defer { mutex.unlock() }
        biometricsEnabled = enabled && hasPasscodeLocked
    }

    // MARK: - Lifecycle

    public func noteDidEnterBackground(at date: Date? = nil) {
        mutex.lock()
        defer { mutex.unlock() }
        backgroundedAt = date ?? now()
    }

    /// Returns true when the app locked itself on the way back in.
    @discardableResult
    public func noteWillEnterForeground(autoLockAfter: TimeInterval) -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        defer { backgroundedAt = nil }
        guard let leftAt = backgroundedAt else { return false }
        if now().timeIntervalSince(leftAt) >= autoLockAfter {
            state = hasPasscodeLocked ? .locked : .needsPasscode
            return true
        }
        return false
    }

    // MARK: - Internals

    private var hasPasscodeLocked: Bool {
        record != nil || recordError != nil
    }

    private func clearAttemptsLocked() {
        failedAttempts = 0
        lockoutUntil = nil
        lockoutStage = 0
        attemptStore.clearAttempts()
    }

    private func persistAttemptsLocked() {
        attemptStore.saveAttempts(LockAttempts(failedAttempts: failedAttempts,
                                                lockoutUntil: lockoutUntil,
                                                lockoutStage: lockoutStage))
    }
}
