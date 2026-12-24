import XCTest
import CryptoKit
@testable import VaultCore

final class VaultCipherTests: XCTestCase {

    private let cipher = VaultCipher()
    private let key = SymmetricKey(size: .bits256)

    func testRoundTripReturnsTheOriginalBytes() throws {
        let plaintext = Data("a photo would be much longer than this, but the maths is the same".utf8)
        let sealed = try cipher.seal(plaintext, using: key)
        XCTAssertNotEqual(sealed, plaintext)
        XCTAssertEqual(try cipher.open(sealed, using: key), plaintext)
    }

    func testEnvelopeCarriesTheVersionByte() throws {
        let sealed = try cipher.seal(Data([1, 2, 3]), using: key)
        XCTAssertEqual(sealed[sealed.startIndex], VaultCipher.envelopeVersion)
    }

    func testEnvelopeDoesNotContainThePlaintext() throws {
        let marker = "SECRET-MARKER-12345"
        let sealed = try cipher.seal(Data(marker.utf8), using: key)
        XCTAssertNil(sealed.range(of: Data(marker.utf8)),
                     "the encrypted envelope still contains the plaintext")
    }

    func testEverySealUsesAFreshNonce() throws {
        let plaintext = Data("same bytes".utf8)
        let first = try cipher.seal(plaintext, using: key)
        let second = try cipher.seal(plaintext, using: key)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try cipher.open(first, using: key), plaintext)
        XCTAssertEqual(try cipher.open(second, using: key), plaintext)
    }

    func testOneFlippedByteIsRejected() throws {
        var sealed = try cipher.seal(Data("tamper me".utf8), using: key)
        let last = sealed.index(before: sealed.endIndex)
        sealed[last] = sealed[last] ^ 0x01
        assertThrows(try cipher.open(sealed, using: key)) { error in
            XCTAssertEqual(error as? VaultCipher.CipherError, .authenticationFailed)
        }
    }

    func testTheWrongKeyIsRejected() throws {
        let sealed = try cipher.seal(Data("mine".utf8), using: key)
        let otherKey = SymmetricKey(size: .bits256)
        assertThrows(try cipher.open(sealed, using: otherKey)) { error in
            XCTAssertEqual(error as? VaultCipher.CipherError, .authenticationFailed)
        }
    }

    func testAWrongVersionIsRejected() throws {
        var sealed = try cipher.seal(Data("version".utf8), using: key)
        sealed[sealed.startIndex] = 99
        assertThrows(try cipher.open(sealed, using: key)) { error in
            XCTAssertEqual(error as? VaultCipher.CipherError, .unsupportedVersion)
        }
    }

    func testEmptyAndTruncatedEnvelopesAreRejected() throws {
        assertThrows(try cipher.open(Data(), using: key)) { error in
            XCTAssertEqual(error as? VaultCipher.CipherError, .malformedEnvelope)
        }
        assertThrows(try cipher.open(Data([VaultCipher.envelopeVersion]), using: key)) { error in
            XCTAssertEqual(error as? VaultCipher.CipherError, .malformedEnvelope)
        }
        let sealed = try cipher.seal(Data("short".utf8), using: key)
        let truncated = Data(sealed.prefix(6))
        XCTAssertThrowsError(try cipher.open(truncated, using: key))
    }

    func testAdditionalAuthenticatedDataHasToMatch() throws {
        let sealed = try cipher.seal(Data("bound".utf8), using: key, authenticating: Data("id-1".utf8))
        XCTAssertEqual(try cipher.open(sealed, using: key, authenticating: Data("id-1".utf8)),
                       Data("bound".utf8))
        XCTAssertThrowsError(try cipher.open(sealed, using: key, authenticating: Data("id-2".utf8)))
    }
}
