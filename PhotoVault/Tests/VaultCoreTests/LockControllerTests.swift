import XCTest
@testable import VaultCore

final class LockControllerTests: XCTestCase {

    private func makeLock(clock: TestClock = TestClock(),
                          store: PasscodeRecordStore = InMemoryPasscodeRecordStore(),
                          attempts: LockAttemptStore = InMemoryAttemptStore()) -> LockController {
        LockController(store: store, attempts: attempts, now: clock.provider, iterations: 200)
    }

    func testStartsAskingForAPasscodeWhenNoneIsSet() {
        let lock = makeLock()
        XCTAssertEqual(lock.state, .needsPasscode)
        XCTAssertFalse(lock.hasPasscode)
        XCTAssertEqual(lock.unlock(passcode: "123456"), .notConfigured)
    }

    func testSettingAPasscodeUnlocksAndSurvivesARestart() throws {
        let store = InMemoryPasscodeRecordStore()
        let lock = makeLock(store: store)
        try lock.setPasscode("246810")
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
        try lock.setPasscode("135790")
        lock.lock()
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "000000"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "135790"), .success)
        XCTAssertEqual(lock.state, .unlocked)
    }

    func testFiveWrongTriesLockTheKeypadUntilTheWaitIsOver() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("112233")
        lock.lock()

        for attempt in 1...4 {
            XCTAssertEqual(lock.unlock(passcode: "999999"),
                           .wrongPasscode(remainingAttempts: 5 - attempt))
        }
        let until = clock.now.addingTimeInterval(60)
        XCTAssertEqual(lock.unlock(passcode: "999999"), .lockedOut(until: until))
        XCTAssertEqual(lock.state, .locked)

        XCTAssertEqual(lock.unlock(passcode: "112233"), .lockedOut(until: until),
                       "the right passcode must not work during the lockout")

        clock.advance(61)
        XCTAssertEqual(lock.unlock(passcode: "112233"), .success)
    }

    /// The old lock was a pair of plain properties, so closing the app handed
    /// out five fresh guesses.
    func testTheLockoutSurvivesRestartingTheApp() throws {
        let clock = TestClock()
        let store = InMemoryPasscodeRecordStore()
        let attempts = InMemoryAttemptStore()
        let lock = makeLock(clock: clock, store: store, attempts: attempts)
        try lock.setPasscode("778899")
        lock.lock()

        for _ in 1...5 {
            _ = lock.unlock(passcode: "000000")
        }
        let until = clock.now.addingTimeInterval(60)
        XCTAssertEqual(lock.lockoutUntil, until)

        let afterRestart = makeLock(clock: clock, store: store, attempts: attempts)
        XCTAssertEqual(afterRestart.lockoutUntil, until,
                       "restarting must not clear the lockout")
        XCTAssertEqual(afterRestart.unlock(passcode: "778899"), .lockedOut(until: until))
    }

    func testTheWaitGrowsWithEveryLockout() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("101112")
        lock.lock()

        for _ in 1...5 { _ = lock.unlock(passcode: "000000") }
        XCTAssertEqual(lock.lockoutUntil, clock.now.addingTimeInterval(60))

        clock.advance(61)
        for _ in 1...5 { _ = lock.unlock(passcode: "000000") }
        XCTAssertEqual(lock.lockoutUntil, clock.now.addingTimeInterval(300),
                       "the second lockout should be five minutes, not another minute")
    }

    func testAGoodPasscodeResetsTheFailedCount() throws {
        let lock = makeLock()
        try lock.setPasscode("445566")
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "000001"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.unlock(passcode: "445566"), .success)
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "000001"), .wrongPasscode(remainingAttempts: 4),
                       "the counter should have started over")
    }

    func testTheAppLocksItselfWhenItWasAwayTooLong() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("778899")
        XCTAssertEqual(lock.state, .unlocked)

        lock.noteDidEnterBackground(at: clock.now)
        clock.advance(90)
        XCTAssertTrue(lock.noteWillEnterForeground(autoLockAfter: 60))
        XCTAssertEqual(lock.state, .locked)
    }

    func testTheAppStaysOpenAfterAShortTrip() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("778899")

        lock.noteDidEnterBackground(at: clock.now)
        clock.advance(5)
        XCTAssertFalse(lock.noteWillEnterForeground(autoLockAfter: 60))
        XCTAssertEqual(lock.state, .unlocked)
    }

    func testLockImmediatelySettingClosesTheVaultEveryTime() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("101010")
        lock.noteDidEnterBackground(at: clock.now)
        XCTAssertTrue(lock.noteWillEnterForeground(autoLockAfter: 0))
        XCTAssertEqual(lock.state, .locked)
    }

    func testChangingThePasscodeNeedsTheCurrentOne() throws {
        let lock = makeLock()
        try lock.setPasscode("654321")
        XCTAssertThrowsError(try lock.changePasscode(current: "000000", new: "111222"))
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "654321"), .success)

        try lock.changePasscode(current: "654321", new: "111222")
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "654321"), .wrongPasscode(remainingAttempts: 4))
        XCTAssertEqual(lock.unlock(passcode: "111222"), .success)
    }

    func testRemovingThePasscodeNeedsTheCurrentOneAndClearsTheAttempts() throws {
        let clock = TestClock()
        let lock = makeLock(clock: clock)
        try lock.setPasscode("222333")
        lock.lock()
        _ = lock.unlock(passcode: "000000")
        XCTAssertThrowsError(try lock.removePasscode(current: "444555"))
        XCTAssertTrue(lock.hasPasscode)

        try lock.removePasscode(current: "222333")
        XCTAssertFalse(lock.hasPasscode)
        XCTAssertEqual(lock.state, .needsPasscode)
        XCTAssertEqual(lock.failedAttempts, 0)
        XCTAssertNil(lock.lockoutUntil)
    }

    func testBiometricsOnlyUnlockWhenTheyAreOnAndAPasscodeExists() throws {
        let lock = makeLock()
        lock.setBiometricsEnabled(true)
        XCTAssertFalse(lock.biometricsEnabled, "no passcode yet, so nothing to unlock")

        try lock.setPasscode("303030")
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
        try lock.setPasscode("303030")
        lock.setBiometricsEnabled(true)
        lock.lock()
        for _ in 1...5 { _ = lock.unlock(passcode: "000000") }
        XCTAssertNotNil(lock.lockoutUntil)

        lock.unlockAfterBiometricSuccess()
        XCTAssertNil(lock.lockoutUntil)
        XCTAssertEqual(lock.state, .unlocked)
    }

    /// A record that exists but cannot be read must not look like a fresh
    /// install: that would invite anyone to set a new passcode.
    func testAnUnreadablePasscodeRecordKeepsTheVaultShut() {
        let broken = BrokenPasscodeStore()
        let lock = LockController(store: broken, attempts: InMemoryAttemptStore(), iterations: 200)
        XCTAssertEqual(lock.state, .locked)
        XCTAssertTrue(lock.hasPasscode)
        XCTAssertTrue(lock.isUnavailable)
        XCTAssertEqual(lock.unlock(passcode: "123456"), .unavailable)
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
