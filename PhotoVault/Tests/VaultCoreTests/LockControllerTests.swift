import XCTest
@testable import VaultCore

final class LockControllerTests: XCTestCase {

    private func makeLock(clock: TestClock = TestClock(),
                          store: PasscodeRecordStore = InMemoryPasscodeRecordStore(),
                          attempts: LockAttemptStore = InMemoryAttemptStore()) -> LockController {
        LockController(store: store, attempts: attempts, now: clock.provider, uptime: { clock.now.timeIntervalSince1970 }, iterations: 200)
    }

    /// The record in the Keychain can come back unreadable while the files are
    /// fine. The envelope still proves the code, so a fresh record is written
    /// instead of leaving the keypad dead for ever.
    func testARecordThatCannotBeReadIsAdoptedOnceTheCodeIsKnown() throws {
        let seeded = InMemoryPasscodeRecordStore()
        try makeLock(store: seeded).setPasscode("24681024")
        let store = FailingRecordStore(record: seeded.record)
        store.failLoad = true

        let lock = makeLock(store: store)
        XCTAssertTrue(lock.isUnavailable, "an unreadable record must not look like no passcode")
        XCTAssertEqual(lock.unlock(passcode: "24681024"), .unavailable)

        try lock.adoptPasscode("24681024")
        XCTAssertEqual(lock.state, .unlocked)
        XCTAssertFalse(lock.isUnavailable)
        XCTAssertNoThrow(try lock.verifyCurrentPasscode("24681024"))

        // And the record it wrote is the one that opens after a restart.
        let afterRestart = makeLock(store: store)
        XCTAssertEqual(afterRestart.unlock(passcode: "24681024"), .success)
    }

    func testStartsAskingForAPasscodeWhenNoneIsSet() {
        let lock = makeLock()
        XCTAssertEqual(lock.state, .needsPasscode)
        XCTAssertFalse(lock.hasPasscode)
        XCTAssertEqual(lock.unlock(passcode: "12345678"), .notConfigured)
    }

    func testSettingAPasscodeUnlocksAndSurvivesARestart() throws {
        let store = InMemoryPasscodeRecordStore()
        let lock = makeLock(store: store)
        try lock.setPasscode("24681024")
        XCTAssertEqual(lock.state, .unlocked)
        XCTAssertTrue(lock.hasPasscode)

        let afterRestart = makeLock(store: store)
        XCTAssertEqual(afterRestart.state, .locked,
                       "a vault with a passcode must start locked")
    }

    func testPasscodesThatAreNotSixDigitsAreRefused() {
        let lock = makeLock()
        for bad in ["", "1234", "12345", "1234567", "12345a", "abcdef", "12 456"] {
            XCTAssertThrowsError(try lock.setPasscode(bad), "accepted \(bad)")
        }
        XCTAssertEqual(lock.state, .needsPasscode)
    }

    func testTheRightPasscodeUnlocksAndTheWrongOneDoesNot() throws {
        let lock = makeLock()
        try lock.setPasscode("13579013")
        lock.lock()
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "00000000"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "13579013"), .success)
        XCTAssertEqual(lock.state, .unlocked)
    }

    func testFiveWrongTriesLockTheKeypadUntilTheWaitIsOver() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("11223311")
        lock.lock()

        for attempt in 1...4 {
            XCTAssertEqual(lock.unlock(passcode: "99999999"),
                           .wrongPasscode(remainingAttempts: 5 - attempt))
        }
        let until = clock.now.addingTimeInterval(60)
        XCTAssertEqual(lock.unlock(passcode: "99999999"), .lockedOut(until: until))
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "11223311"), .lockedOut(until: until),
                       "the right passcode must not work during the lockout")

        clock.advance(61)
        XCTAssertEqual(lock.unlock(passcode: "11223311"), .success)
    }

    /// The old lock was a pair of plain properties, so closing the app handed
    /// out five fresh guesses.
    func testTheLockoutSurvivesRestartingTheApp() throws {
        let clock = TestClock()
        let store = InMemoryPasscodeRecordStore()
        let attempts = InMemoryAttemptStore()
        let lock = makeLock(clock: clock, store: store, attempts: attempts)
        try lock.setPasscode("77889977")
        lock.lock()

        for _ in 1...5 {
            _ = lock.unlock(passcode: "00000000")
        }
        let until = clock.now.addingTimeInterval(60)
        XCTAssertEqual(lock.lockoutUntil, until)

        let afterRestart = makeLock(clock: clock, store: store, attempts: attempts)
        XCTAssertEqual(afterRestart.lockoutUntil, until,
                       "restarting must not clear the lockout")
        XCTAssertEqual(afterRestart.unlock(passcode: "77889977"), .lockedOut(until: until))
    }

    func testTheWaitGrowsWithEveryLockout() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("10111210")
        lock.lock()

        for _ in 1...5 { _ = lock.unlock(passcode: "00000000") }
        XCTAssertEqual(lock.lockoutUntil, clock.now.addingTimeInterval(60))

        clock.advance(61)
        for _ in 1...5 { _ = lock.unlock(passcode: "00000000") }
        XCTAssertEqual(lock.lockoutUntil, clock.now.addingTimeInterval(300),
                       "the second lockout should be five minutes, not another minute")
    }

    func testAGoodPasscodeResetsTheFailedCount() throws {
        let lock = makeLock()
        try lock.setPasscode("44556644")
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "00000100"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.unlock(passcode: "44556644"), .success)
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "00000100"), .wrongPasscode(remainingAttempts: 4),
                       "the counter should have started over")
    }

    func testTheAppLocksItselfWhenItWasAwayTooLong() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("77889977")
        XCTAssertEqual(lock.state, .unlocked)

        lock.noteDidEnterBackground(at: clock.now)
        clock.advance(90)
        XCTAssertTrue(lock.noteWillEnterForeground(autoLockAfter: 60))
        XCTAssertEqual(lock.state, .locked)
    }

    func testTheAppStaysOpenAfterAShortTrip() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("77889977")

        lock.noteDidEnterBackground(at: clock.now)
        clock.advance(5)
        XCTAssertFalse(lock.noteWillEnterForeground(autoLockAfter: 60))
        XCTAssertEqual(lock.state, .unlocked)
    }

    func testLockImmediatelySettingClosesTheVaultEveryTime() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("10101010")
        lock.noteDidEnterBackground(at: clock.now)
        XCTAssertTrue(lock.noteWillEnterForeground(autoLockAfter: 0))
        XCTAssertEqual(lock.state, .locked)
    }

    func testChangingThePasscodeNeedsTheCurrentOne() throws {
        let lock = makeLock()
        try lock.setPasscode("65432165")
        XCTAssertThrowsError(try lock.changePasscode(current: "00000000", new: "11122211"))
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "65432165"), .success)

        try lock.changePasscode(current: "65432165", new: "11122211")
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "65432165"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.unlock(passcode: "11122211"), .success)
    }

    func testRemovingThePasscodeNeedsTheCurrentOneAndClearsTheAttempts() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("22233322")
        lock.lock()
        _ = lock.unlock(passcode: "00000000")
        XCTAssertThrowsError(try lock.removePasscode(current: "44455544"))
        XCTAssertTrue(lock.hasPasscode)

        try lock.removePasscode(current: "22233322")
        XCTAssertFalse(lock.hasPasscode)
        XCTAssertEqual(lock.state, .needsPasscode)
        XCTAssertEqual(lock.failedAttempts, 0)
        XCTAssertNil(lock.lockoutUntil)
    }

    func testBiometricsOnlyUnlockWhenTheyAreOnAndAPasscodeExists() throws {
        let lock = makeLock()
        lock.setBiometricsEnabled(true)
        XCTAssertFalse(lock.biometricsEnabled, "no passcode yet, so nothing to unlock")

        try lock.setPasscode("30303030")
        lock.setBiometricsEnabled(true)
        XCTAssertTrue(lock.biometricsEnabled)

        lock.lock()
        lock.unlockAfterBiometricSuccess()
        XCTAssertEqual(lock.state, .unlocked)

        lock.setBiometricsEnabled(false)
        lock.lock()
        lock.unlockAfterBiometricSuccess()
        XCTAssertEqual(lock.state, .locked, "biometrics are off and must not open the vault")
    }

    func testASuccessfulFaceIdClearsTheWaitAsWell() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("30303030")
        lock.setBiometricsEnabled(true)
        lock.lock()
        for _ in 1...5 { _ = lock.unlock(passcode: "00000000") }
        XCTAssertNotNil(lock.lockoutUntil)

        lock.unlockAfterBiometricSuccess()
        XCTAssertNil(lock.lockoutUntil)
        XCTAssertEqual(lock.state, .unlocked)
    }

    /// A record that exists but cannot be read must not look like a fresh
    /// install: that would invite anyone to set a new passcode.
    func testAnUnreadablePasscodeRecordKeepsTheVaultShut() {
        let broken = BrokenPasscodeStore()
        let lock = LockController(store: broken, attempts: InMemoryAttemptStore(), uptime: { 1_000 }, iterations: 200)
        XCTAssertEqual(lock.state, .locked)
        XCTAssertTrue(lock.hasPasscode)
        XCTAssertTrue(lock.isUnavailable)
        XCTAssertEqual(lock.unlock(passcode: "12345678"), .unavailable)
    }
}

private final class BrokenPasscodeStore: PasscodeRecordStore {
    func loadRecord() throws -> PasscodeHasher.Record? {
        throw PasscodeStoreError.corruptRecord
    }

    func saveRecord(_ record: PasscodeHasher.Record?) throws {
        throw PasscodeStoreError.corruptRecord
    }
}

/// A record store whose read can be made to fail, the way the Keychain does
/// when it is not available yet.
private final class FailingRecordStore: PasscodeRecordStore {
    var record: PasscodeHasher.Record?
    var failLoad = false

    init(record: PasscodeHasher.Record?) {
        self.record = record
    }

    func loadRecord() throws -> PasscodeHasher.Record? {
        if failLoad { throw PasscodeStoreError.unreadable }
        return record
    }

    func saveRecord(_ record: PasscodeHasher.Record?) throws {
        self.record = record
        failLoad = false
    }
}
