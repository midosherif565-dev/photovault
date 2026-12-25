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

    func testTheMasterKeyIsWrappedWithThePasscodeAndNotStoredInTheClear() throws {
        let wrapped = InMemoryWrappedKeyStore()
        let keyring = VaultKeyring(store: InMemoryKeyStore(), wrapped: wrapped)
        keyring.wrapIterations = 500

        let key = try keyring.createWrappedKey(passcode: "12345678")
        XCTAssertNotNil(try wrapped.loadEnvelope())
        XCTAssertNil(try keyring.masterKey(createIfMissing: false),
                     "no raw master key is written anywhere")

        let opened = try XCTUnwrap(try keyring.unwrapKey(passcode: "12345678"))
        XCTAssertEqual(opened.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })
        XCTAssertNil(try keyring.unwrapKey(passcode: "87654321"),
                     "the wrong passcode must not unwrap the key")
    }

    func testChangingThePasscodeRewrapsTheSameMasterKey() throws {
        let wrapped = InMemoryWrappedKeyStore()
        let keyring = VaultKeyring(store: InMemoryKeyStore(), wrapped: wrapped)
        keyring.wrapIterations = 500

        let key = try keyring.createWrappedKey(passcode: "12345678")
        try keyring.rewrapKey(key, passcode: "87654321")

        XCTAssertNil(try keyring.unwrapKey(passcode: "12345678"))
        let reopened = try XCTUnwrap(try keyring.unwrapKey(passcode: "87654321"))
        XCTAssertEqual(reopened.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })
    }
}
