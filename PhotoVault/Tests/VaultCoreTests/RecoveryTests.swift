import XCTest
import CryptoKit
@testable import VaultCore

final class RecoveryTests: XCTestCase {

    func testACodeIsReadableAndLongEnough() {
        let code = RecoveryCode.generate()
        XCTAssertEqual(code.count, RecoveryCode.characterCount)
        XCTAssertTrue(RecoveryCode.isWellFormed(code))
        XCTAssertTrue(code.allSatisfy { RecoveryCode.alphabet.contains($0) })
        XCTAssertNotEqual(code, RecoveryCode.generate())
    }

    func testLookAlikesAndDashesFoldOntoOneCode() {
        let code = "0123456789ABCDEFGHJKMNPQ"
        XCTAssertEqual(RecoveryCode.normalize("0123-4567 89ab cdef ghjk mnpq"), code)
        XCTAssertEqual(RecoveryCode.normalize("O123-4567-89AB-CDEF-GHJK-MNPQ"), code,
                       "an O read off paper is a zero")
        XCTAssertEqual(RecoveryCode.formatted(code), "0123-4567-89AB-CDEF-GHJK-MNPQ")
    }

    func testTheCodeUnwrapsTheVaultKeyAndNothingElseDoes() throws {
        let key = SymmetricKey(size: .bits256)
        let code = RecoveryCode.generate()
        let file = try RecoveryKeyFile.wrap(dek: key, code: code, iterations: 1_000)
        let recovered = try file.unwrap(code: RecoveryCode.formatted(code))
        XCTAssertEqual(recovered.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })

        let wrong = RecoveryCode.generate()
        XCTAssertThrowsError(try file.unwrap(code: wrong)) { error in
            XCTAssertEqual(error as? RecoveryError, .wrongCode)
        }
    }

    func testTheFileOnDiskSurvivesARestart() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        let url = directory.appendingPathComponent(RecoveryKeyFile.fileName)
        let key = SymmetricKey(size: .bits256)
        let code = RecoveryCode.generate()
        try RecoveryKeyFile.wrap(dek: key, code: code, iterations: 1_000).write(to: url)

        let loaded = try XCTUnwrap(RecoveryKeyFile.load(from: url))
        XCTAssertEqual(try loaded.unwrap(code: code).withUnsafeBytes { Data($0) },
                       key.withUnsafeBytes { Data($0) })
        XCTAssertNil(try RecoveryKeyFile.load(from: directory.appendingPathComponent("nothing.json")))
    }

    func testAShortCodeIsRefusedBeforeAnyWorkIsDone() {
        XCTAssertThrowsError(try RecoveryKeyFile.wrap(dek: SymmetricKey(size: .bits256),
                                                      code: "ABCD-EFGH",
                                                      iterations: 1_000)) { error in
            XCTAssertEqual(error as? RecoveryError, .badCode)
        }
    }
}
