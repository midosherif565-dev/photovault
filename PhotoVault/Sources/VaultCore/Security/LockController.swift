import Foundation

public enum PasscodeRule {
    /// Eight digits, not six. A six digit code is a million candidates, which a
    /// determined person with the stored verifier can walk through; eight makes
    /// that a hundred times more expensive on top of the hash cost.
    public static let requiredDigits = 8

    public static func isValid(_ passcode: String) -> Bool {
        guard passcode.count == requiredDigits else { return false }
        return passcode.allSatisfy { "0123456789".contains($0) }
    }
}

/// How guessable an eight digit passcode is, before any hashing.
///
/// This is advisory only. `LockController.setPasscode` still accepts every
/// valid eight digit code, including weak ones, so a vault made by an older
/// build (or a test) keeps opening exactly as it did. The screens use this to
/// steer people away from trivial patterns when they choose a new code.
public enum PasscodeStrength: Int, Equatable, Comparable {
    case trivial = 0
    case weak = 1
    case fair = 2
    case strong = 3

    public static func < (lhs: PasscodeStrength, rhs: PasscodeStrength) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension PasscodeRule {
    /// True for patterns anyone guesses in the first minute: one digit
    /// repeated, a straight run up or down, or a short block repeated
    /// (12341234, 12121212). The UI refuses these for a new passcode; the
    /// core does not, so existing vaults are never locked out by an upgrade.
    public static func isBlockedPattern(_ passcode: String) -> Bool {
        guard isValid(passcode) else { return false }
        let digits = passcode.compactMap { Int(String($0)) }
        guard digits.count == requiredDigits else { return false }
        if Set(digits).count == 1 { return true }
        let ascending = zip(digits, digits.dropFirst()).allSatisfy { $1 == $0 + 1 }
        let descending = zip(digits, digits.dropFirst()).allSatisfy { $1 == $0 - 1 }
        if ascending || descending { return true }
        // A four digit block typed twice (this also covers 12121212).
        if (0..<4).allSatisfy({ digits[$0] == digits[$0 + 4] }) { return true }
        return false
    }

    public static func evaluate(_ passcode: String) -> PasscodeStrength {
        guard isValid(passcode), !isBlockedPattern(passcode) else { return .trivial }
        let distinct = Set(passcode.compactMap { Int(String($0)) }).count
        if distinct >= 6 { return .strong }
        if distinct >= 4 { return .fair }
        return .weak
    }
}

public enum LockError: Error, Equatable {
    case weakPasscode
    case wrongCurrentPasscode
    case cannotStorePasscode
    case lockedOut(until: Date)
}

/// The lock in front of the vault: whether a passcode is set, whether the app
/// is open, how many tries are left, and when the keypad opens again.
///
/// Two things here are deliberately not just in memory. The failed attempt
/// count and the wait are written to a store outside the process, so killing
/// the app is not a way to get five fresh guesses; and the wait grows with each
/// lockout: a minute, five, fifteen, an hour.
///
/// The wait is measured on the monotonic clock. Comparing wall-clock dates let
/// anyone clear a lockout by moving the phone's clock forward, and let an
/// auto-lock be skipped by moving it back.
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
    public private(set) var lockoutStage: Int = 0
    public private(set) var biometricsEnabled: Bool = false
    /// Set when the stored passcode record exists but cannot be read. The vault
    /// stays shut instead of falling back to "choose a new passcode".
    public private(set) var recordError: Error?
    /// Set when the attempt record could not be read or written. The keypad
    /// stays closed rather than handing out a fresh set of guesses.
    public private(set) var attemptStoreError: Error?

    public var maxFailedAttempts: Int = 5
    public var iterations: Int

    private let store: PasscodeRecordStore
    private let attemptStore: LockAttemptStore
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    private var record: PasscodeHasher.Record?
    private var backgroundedAtUptime: TimeInterval?
    private let mutex = NSRecursiveLock()

    /// Seconds left on the current wait, and the monotonic reading it was
    /// written at, so time passing can be subtracted without trusting the
    /// wall clock.
    private var lockoutRemaining: TimeInterval?
    private var lockoutSavedUptime: TimeInterval?
    private var lockoutSavedWall: Date?

    public init(store: PasscodeRecordStore,
                attempts: LockAttemptStore = InMemoryAttemptStore(),
                now: @escaping () -> Date = Date.init,
                uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                iterations: Int = PasscodeHasher.defaultIterations) {
        self.store = store
        self.attemptStore = attempts
        self.now = now
        self.uptime = uptime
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

        do {
            if let saved = try attempts.loadAttempts() {
                self.failedAttempts = saved.failedAttempts
                self.lockoutStage = saved.lockoutStage
                if let remaining = saved.lockoutRemaining, remaining > 0 {
                    self.lockoutRemaining = remaining
                    self.lockoutSavedUptime = saved.savedAtUptime
                    self.lockoutSavedWall = saved.savedAt
                } else if let legacy = saved.lockoutUntil {
                    // Written by a build that used the wall clock. Keep the wait
                    // rather than dropping it on upgrade.
                    let remaining = legacy.timeIntervalSince(now())
                    if remaining > 0 {
                        self.lockoutRemaining = remaining
                        self.lockoutSavedUptime = uptime()
                        self.lockoutSavedWall = now()
                    }
                }
            }
        } catch {
            // An attempt record that cannot be read is not "no attempts yet":
            // that would be five fresh guesses for anyone who can corrupt it.
            self.attemptStoreError = error
            self.failedAttempts = maxFailedAttempts
            self.lockoutRemaining = LockController.escalation[0]
            self.lockoutSavedUptime = uptime()
            self.lockoutSavedWall = now()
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

    /// A Keychain read that failed at launch is not proof the record is gone.
    /// The first failure used to be held for the life of the process, so the
    /// right passcode answered `.unavailable` and the vault could not be opened
    /// again without reinstalling the app.
    public func reloadRecord() {
        mutex.lock()
        defer { mutex.unlock() }
        reloadRecordLocked()
    }

    private func reloadRecordLocked() {
        do {
            let loaded = try store.loadRecord()
            record = loaded
            recordError = nil
            if state != .unlocked {
                state = loaded == nil ? .needsPasscode : .locked
            }
        } catch {
            recordError = error
        }
    }

    /// The wall-clock moment the keypad opens again, for the screen to count
    /// down. The wait itself is measured monotonically.
    public var lockoutUntil: Date? {
        mutex.lock()
        defer { mutex.unlock() }
        refreshLockoutLocked()
        guard let remaining = lockoutRemaining, remaining > 0 else { return nil }
        return now().addingTimeInterval(remaining)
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

    /// Checking the current passcode here is a check, not a guess: going
    /// through unlock() spent an attempt and escalated the lockout, so five
    /// typos on the change screen locked the keypad for a minute, then five
    /// more for five minutes, while the screen only said "wrong passcode".
    public func changePasscode(current: String, new: String) throws {
        try verifyCurrentPasscode(current)
        try setPasscode(new)
    }

    /// Writes a fresh record for a passcode that has already been proved
    /// somewhere else, and opens the lock with it.
    ///
    /// The record in the Keychain can come back unreadable while the files it
    /// protects are fine. The key envelope is sealed under the same passcode,
    /// so a code that opens the envelope is the code; without this the keypad
    /// stayed dead for ever and the vault could only be reached by erasing it.
    public func adoptPasscode(_ passcode: String) throws {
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

    /// Checks the current passcode without spending an attempt and without
    /// touching the record, so a change can be ordered: verify, rewrap the key,
    /// and only then commit the new record.
    public func verifyCurrentPasscode(_ passcode: String) throws {
        mutex.lock()
        refreshLockoutLocked()
        let remaining = lockoutRemaining
        let record = self.record
        let error = self.recordError
        mutex.unlock()

        if let remaining = remaining, remaining > 0 {
            throw LockError.lockedOut(until: now().addingTimeInterval(remaining))
        }
        guard error == nil, let record = record else { throw LockError.wrongCurrentPasscode }
        guard PasscodeHasher.verify(passcode: passcode, record: record) else {
            throw LockError.wrongCurrentPasscode
        }
    }

    /// Drops the passcode record and goes back to "choose a passcode". Only for
    /// a reset that has already moved the vault folder aside: the files it
    /// pointed at are gone from this app's view, and the record left behind is
    /// the same lock asking for the same forgotten code for ever.
    public func forgetPasscode() throws {
        mutex.lock()
        defer { mutex.unlock() }
        do {
            try store.saveRecord(nil)
        } catch {
            throw LockError.cannotStorePasscode
        }
        record = nil
        recordError = nil
        biometricsEnabled = false
        clearAttemptsLocked()
        state = .needsPasscode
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

        // One retry: the read may simply have been too early last time.
        if recordError != nil { reloadRecordLocked() }
        guard recordError == nil else { return .unavailable }
        guard let record = record else { return .notConfigured }

        refreshLockoutLocked()
        if let remaining = lockoutRemaining, remaining > 0 {
            return .lockedOut(until: now().addingTimeInterval(remaining))
        }

        if PasscodeHasher.verify(passcode: passcode, record: record) {
            clearAttemptsLocked()
            state = .unlocked
            return .success
        }

        failedAttempts += 1
        if failedAttempts >= maxFailedAttempts {
            let wait = LockController.escalation[min(lockoutStage, LockController.escalation.count - 1)]
            lockoutRemaining = wait
            lockoutSavedUptime = uptime()
            lockoutSavedWall = now()
            lockoutStage += 1
            failedAttempts = 0
            state = .locked
            if !persistAttemptsLocked() {
                // A wait that cannot be written is not a wait anyone has to
                // respect, so it is held for the longest step instead.
                lockoutRemaining = LockController.escalation[LockController.escalation.count - 1]
            }
            return .lockedOut(until: now().addingTimeInterval(lockoutRemaining ?? wait))
        }
        state = .locked
        _ = persistAttemptsLocked()
        return .wrongPasscode(remainingAttempts: maxFailedAttempts - failedAttempts)
    }

    public func lockoutRemainingSeconds() -> Int {
        mutex.lock()
        defer { mutex.unlock() }
        refreshLockoutLocked()
        guard let remaining = lockoutRemaining, remaining > 0 else { return 0 }
        return Int(remaining.rounded(.up))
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
        if let date = date {
            // Tests pass a wall-clock moment; the monotonic reading is taken
            // now and the wall time is only used to work out the offset.
            backgroundedAtUptime = uptime() - now().timeIntervalSince(date)
        } else {
            backgroundedAtUptime = uptime()
        }
    }

    /// Returns true when the app locked itself on the way back in.
    @discardableResult
    public func noteWillEnterForeground(autoLockAfter: TimeInterval) -> Bool {
        mutex.lock()
        defer { mutex.unlock() }
        defer { backgroundedAtUptime = nil }
        guard let leftAt = backgroundedAtUptime else { return false }
        let away = uptime() - leftAt
        if away < 0 {
            // The phone rebooted while the app was in the background, so the
            // monotonic clock restarted. Locking is the safe answer.
            state = hasPasscodeLocked ? .locked : .needsPasscode
            return true
        }
        if away >= autoLockAfter {
            state = hasPasscodeLocked ? .locked : .needsPasscode
            return true
        }
        return false
    }

    // MARK: - Internals

    private var hasPasscodeLocked: Bool {
        record != nil || recordError != nil
    }

    /// Subtracts the time that has passed from the stored wait. The monotonic
    /// clock is used when it can be trusted; if it went backwards the phone
    /// rebooted, and the wall clock is the only thing left to measure with.
    private func refreshLockoutLocked() {
        guard let remaining = lockoutRemaining else { return }
        var elapsed: TimeInterval
        if let saved = lockoutSavedUptime {
            let monotonic = uptime() - saved
            if monotonic >= 0 {
                elapsed = monotonic
            } else if let savedWall = lockoutSavedWall {
                elapsed = max(0, now().timeIntervalSince(savedWall))
            } else {
                elapsed = 0
            }
        } else if let savedWall = lockoutSavedWall {
            elapsed = max(0, now().timeIntervalSince(savedWall))
        } else {
            elapsed = 0
        }
        let left = remaining - elapsed
        if left <= 0 {
            lockoutRemaining = nil
            lockoutSavedUptime = nil
            lockoutSavedWall = nil
        } else {
            lockoutRemaining = left
            lockoutSavedUptime = uptime()
            lockoutSavedWall = now()
        }
    }

    private func clearAttemptsLocked() {
        failedAttempts = 0
        lockoutStage = 0
        lockoutRemaining = nil
        lockoutSavedUptime = nil
        lockoutSavedWall = nil
        do {
            try attemptStore.clearAttempts()
        } catch {
            attemptStoreError = error
        }
    }

    @discardableResult
    private func persistAttemptsLocked() -> Bool {
        let snapshot = LockAttempts(failedAttempts: failedAttempts,
                                    lockoutStage: lockoutStage,
                                    lockoutRemaining: lockoutRemaining,
                                    savedAtUptime: lockoutSavedUptime ?? uptime(),
                                    savedAt: lockoutSavedWall ?? now())
        do {
            try attemptStore.saveAttempts(snapshot)
            return true
        } catch {
            attemptStoreError = error
            return false
        }
    }
}
