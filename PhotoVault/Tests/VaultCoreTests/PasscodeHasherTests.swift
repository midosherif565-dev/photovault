import XCTest
@testable import VaultCore

final class PasscodeHasherTests: XCTestCase {

    /// Published PBKDF2-HMAC-SHA256 vectors. If the derivation in the app ever
    /// drifts, these stop matching and a passcode would no longer open a vault
    /// that was created before the change.
    func testPBKDF2MatchesPublishedVectors() {
        let cases: [(password: String, salt: String, iterations: Int, length: Int, expected: String)] = [
            ("password", "salt", 1, 32,
             "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"),
            ("password", "salt", 2, 32,
             "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"),
            ("password", "salt", 4096, 32,
             "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"),
            ("passwordPASSWORDpassword", "saltSALTsaltSALTsaltSALTsaltSALTsalt", 4096, 40,
             "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1c635518c7dac47e9")
        ]

        for item in cases {
            let derived = PasscodeHasher.pbkdf2(password: Data(item.password.utf8),
                                                salt: Data(item.salt.utf8),
                                                iterations: item.iterations,
                                                keyLength: item.length)
            XCTAssertEqual(derived.count, item.length)
            XCTAssertEqual(derived.hexString, item.expected,
                           "derivation changed for \(item.iterations) rounds")
        }
    }

    func testRecordVerifiesOnlyTheRightPasscode() throws {
        let record = try PasscodeHasher.makeRecord(passcode: "482913", iterations: 1_000)
        XCTAssertTrue(PasscodeHasher.verify(passcode: "482913", record: record))
        XCTAssertFalse(PasscodeHasher.verify(passcode: "482914", record: record))
        XCTAssertFalse(PasscodeHasher.verify(passcode: "", record: record))
        XCTAssertFalse(PasscodeHasher.verify(passcode: "4829130", record: record))
    }

    func testSaltIsDifferentEveryTime() throws {
        let first = try PasscodeHasher.makeRecord(passcode: "111111", iterations: 500)
        let second = try PasscodeHasher.makeRecord(passcode: "111111", iterations: 500)
        XCTAssertNotEqual(first.salt, second.salt)
        XCTAssertNotEqual(first.hash, second.hash,
                          "the same passcode must not produce the same hash twice")
    }

    func testRecordSurvivesAJSONRoundTrip() throws {
        let record = try PasscodeHasher.makeRecord(passcode: "902100", iterations: 500)
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(PasscodeHasher.Record.self, from: data)
        XCTAssertEqual(decoded, record)
        XCTAssertTrue(PasscodeHasher.verify(passcode: "902100", record: decoded))
    }

    func testEmptyPasscodeAndZeroIterationsAreRejected() {
        XCTAssertThrowsError(try PasscodeHasher.makeRecord(passcode: "", iterations: 10))
        XCTAssertThrowsError(try PasscodeHasher.makeRecord(passcode: "123456", iterations: 0))
    }

    func testConstantTimeCompareIsExact() {
        XCTAssertTrue(PasscodeHasher.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 3])))
        XCTAssertFalse(PasscodeHasher.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 4])))
        XCTAssertFalse(PasscodeHasher.constantTimeEquals(Data([1, 2, 3]), Data([1, 2])))
    }

    func testTheDefaultCostIsTwoMillionRounds() {
        // Raised from a million when the wrapped key started keeping a copy on
        // disk: an eight digit code against a file is the one attack that can
        // run offline, so the rounds are what buys the time.
        XCTAssertEqual(PasscodeHasher.defaultIterations, 2_000_000)
    }

    /// A record whose hash is one byte long used to be compared against a one
    /// byte derivation, so a wrong code passed one time in 256.
    func testAShortStoredHashNeverVerifiesAWrongCode() {
        for byte in 0...255 {
            let record = PasscodeHasher.Record(salt: PasscodeHasher.randomSalt(),
                                               iterations: 1,
                                               hash: Data([UInt8(byte)]))
            XCTAssertFalse(PasscodeHasher.verify(passcode: "00000000", record: record))
        }
    }
}
