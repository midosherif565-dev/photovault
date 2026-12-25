import XCTest
@testable import VaultCore

/// The strength check is advisory: the core still accepts every valid eight
/// digit code (so older vaults and these tests keep working), and the screens
/// use this to refuse patterns anyone guesses first.
final class PasscodeStrengthTests: XCTestCase {

    func testRepeatedAndSequentialPatternsAreBlocked() {
        for pattern in ["00000000", "11111111", "12345678", "87654321",
                        "12341234", "12121212", "55555555", "98765432"] {
            XCTAssertTrue(PasscodeRule.isBlockedPattern(pattern), "accepted \(pattern)")
            XCTAssertEqual(PasscodeRule.evaluate(pattern), .trivial, pattern)
        }
    }

    func testOrdinaryCodesAreNotBlocked() {
        for code in ["24681024", "13579013", "11223311", "77889977", "10111210"] {
            XCTAssertFalse(PasscodeRule.isBlockedPattern(code), "blocked \(code)")
        }
    }

    func testStrengthGrowsWithDistinctDigits() {
        XCTAssertEqual(PasscodeRule.evaluate("11223311"), .weak)
        XCTAssertEqual(PasscodeRule.evaluate("11223344"), .fair)
        XCTAssertEqual(PasscodeRule.evaluate("24681035"), .strong)
    }

    func testInvalidCodesEvaluateAsTrivial() {
        XCTAssertEqual(PasscodeRule.evaluate("1234"), .trivial)
        XCTAssertEqual(PasscodeRule.evaluate("12345a"), .trivial)
        XCTAssertFalse(PasscodeRule.isBlockedPattern("1234"))
    }

    /// The compatibility promise: a weak code set by an older build still
    /// opens. Blocking lives in the screens, never in the core.
    func testAWeakButValidCodeStillSetsAndUnlocks() throws {
        let store = InMemoryPasscodeRecordStore()
        let lock = LockController(store: store,
                                  attempts: InMemoryAttemptStore(),
                                  iterations: 200)
        try lock.setPasscode("12345678")
        lock.lock()
        XCTAssertEqual(lock.unlock(passcode: "12345678"), .success)
    }
}
