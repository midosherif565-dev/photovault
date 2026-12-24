import XCTest
import CryptoKit
@testable import VaultCore

final class VaultKeyringTests: XCTestCase {

    func testTheMasterKeyIsCreatedOnceAndKept() throws {
        let store = InMemoryKeyStore()
        let keyring = VaultKeyring(store: store)

        let first = try XCTUnwrap(try keyring.masterKey())
        let second = try XCTUnwrap(try keyring.masterKey())
        XCTAssertEqual(first.withUnsafeBytes { Data($0) },
                       second.withUnsafeBytes { Data($0) })

        let reopened = VaultKeyring(store: store)
        let third = try XCTUnwrap(try reopened.masterKey())
        XCTAssertEqual(first.withUnsafeBytes { Data($0) },
                       third.withUnsafeBytes { Data($0) },
                       "a restart must not make a new key, or the vault cannot be read")
    }

    func testWithoutCreateTheKeyringDoesNotInventAKey() throws {
        let keyring = VaultKeyring(store: InMemoryKeyStore())
        XCTAssertNil(try keyring.masterKey(createIfMissing: false))
        XCTAssertTrue(try InMemoryKeyStore().loadKey() == nil)
    }

    func testDestroyingTheKeyLeavesNothingBehind() throws {
        let store = InMemoryKeyStore()
        let keyring = VaultKeyring(store: store)
        _ = try keyring.masterKey()
        try keyring.destroyKey()
        XCTAssertNil(try store.loadKey())
    }

    func testAStoredKeyStillOpensWhatItEncrypted() throws {
        let store = InMemoryKeyStore()
        let key = try XCTUnwrap(try VaultKeyring(store: store).masterKey())
        let cipher = VaultCipher()
        let sealed = try cipher.seal(Data("photo".utf8), using: key)

        let reopened = try XCTUnwrap(try VaultKeyring(store: store).masterKey())
        XCTAssertEqual(try cipher.open(sealed, using: reopened), Data("photo".utf8))
    }
}
