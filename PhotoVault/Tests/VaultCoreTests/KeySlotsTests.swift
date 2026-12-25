import XCTest
import CryptoKit
@testable import VaultCore

final class KeySlotsTests: XCTestCase {

    private func pepper() -> Data { Data(repeating: 0x2A, count: 32) }

    func testAnySlotOpensTheSameKey() throws {
        let dek = SymmetricKey(size: .bits256)
        let pepper = pepper()
        let passcode = try KeySlotsCrypto.wrap(dek: dek, secret: Data("12345678".utf8),
                                               kind: .passcode, iterations: 1_000, pepper: pepper)
        let recovery = try KeySlotsCrypto.wrap(dek: dek, secret: Data("RECOVERYCODE".utf8),
                                               kind: .recovery, iterations: 1_000, pepper: pepper)
        let device = try KeySlotsCrypto.wrap(dek: dek, secret: Data(repeating: 9, count: 32),
                                             kind: .device, iterations: 1_000, pepper: pepper)

        let expected = dek.withUnsafeBytes { Data($0) }
        XCTAssertEqual(try KeySlotsCrypto.unwrap(passcode, secret: Data("12345678".utf8), pepper: pepper)
            .withUnsafeBytes { Data($0) }, expected)
        XCTAssertEqual(try KeySlotsCrypto.unwrap(recovery, secret: Data("RECOVERYCODE".utf8), pepper: pepper)
            .withUnsafeBytes { Data($0) }, expected)
        XCTAssertEqual(try KeySlotsCrypto.unwrap(device, secret: Data(repeating: 9, count: 32), pepper: pepper)
            .withUnsafeBytes { Data($0) }, expected)
    }

    func testThePepperIsWhatMakesACopiedFileUseless() throws {
        let dek = SymmetricKey(size: .bits256)
        let slot = try KeySlotsCrypto.wrap(dek: dek, secret: Data("12345678".utf8),
                                           kind: .passcode, iterations: 1_000, pepper: pepper())
        // Same slot file, a phone whose Keychain holds a different pepper.
        XCTAssertThrowsError(try KeySlotsCrypto.unwrap(slot,
                                                       secret: Data("12345678".utf8),
                                                       pepper: Data(repeating: 0x11, count: 32))) { error in
            XCTAssertEqual(error as? KeySlotError, .wrongSecret)
        }
        XCTAssertThrowsError(try KeySlotsCrypto.unwrap(slot, secret: Data("12345678".utf8), pepper: nil)) { error in
            XCTAssertEqual(error as? KeySlotError, .noPepper)
        }
    }

    func testTheMigrationFromTheOldEnvelopeKeepsEveryFileReadable() throws {
        let key = SymmetricKey(size: .bits256)
        // An old-style vault: one envelope wrapped under the passcode.
        let keyring = VaultKeyring(store: InMemoryKeyStore(), wrapped: InMemoryWrappedKeyStore())
        let envelope = try keyring.wrapEnvelope(key, passcode: "12345678")
        let recovered = try XCTUnwrap(try keyring.unwrap(envelope: envelope, passcode: "12345678"))
        XCTAssertEqual(recovered.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })

        let directory = try Fixture.makeTemporaryDirectory()
        let store = KeySlotStore(fileURL: directory.appendingPathComponent(KeySlots.fileName))
        let deviceSecret = Data(repeating: 7, count: 32)
        let slots = try store.migrate(dek: key,
                                      passcode: "12345678",
                                      recovery: nil,
                                      biometricSecret: nil,
                                      deviceSecret: deviceSecret,
                                      pepper: pepper(),
                                      iterations: 1_000)
        XCTAssertEqual(Set(slots.kinds), Set([.passcode, .device]))
        let loaded = try XCTUnwrap(try store.load())
        XCTAssertEqual(loaded, slots)
        XCTAssertEqual(try KeySlotsCrypto.unwrap(try store.slotOrThrow(loaded, .passcode),
                                                 secret: Data("12345678".utf8),
                                                 pepper: pepper()).withUnsafeBytes { Data($0) },
                       key.withUnsafeBytes { Data($0) })
        XCTAssertFalse(store.hasStaging())
    }

    func testAnInterruptedMigrationLeavesTheOldWayIn() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        let url = directory.appendingPathComponent(KeySlots.fileName)
        let store = KeySlotStore(fileURL: url)
        // A previous attempt died after writing the staging file.
        try Data("half written".utf8).write(to: url.appendingPathExtension("new"))
        XCTAssertNil(try store.load(), "the real file was never replaced, so the old envelope still opens the vault")
        XCTAssertTrue(store.hasStaging())
        store.discardStaging()
        XCTAssertFalse(store.hasStaging())
    }

    func testTheRecoverySlotIsTheRecoveryCode() throws {
        let key = SymmetricKey(size: .bits256)
        let code = RecoveryCode.generate()
        let recoveryFile = try RecoveryKeyFile.wrap(dek: key, code: code, iterations: 1_000)
        let directory = try Fixture.makeTemporaryDirectory()
        let store = KeySlotStore(fileURL: directory.appendingPathComponent(KeySlots.fileName))
        let slots = try store.migrate(dek: key,
                                      passcode: "12345678",
                                      recovery: recoveryFile,
                                      biometricSecret: nil,
                                      deviceSecret: Data(repeating: 3, count: 32),
                                      pepper: pepper(),
                                      iterations: 1_000)
        let slot = try store.slotOrThrow(slots, .recovery)
        XCTAssertEqual(slot.salt, recoveryFile.salt)
        // And the recovery file still opens on its own, unchanged.
        XCTAssertEqual(try recoveryFile.unwrap(code: code).withUnsafeBytes { Data($0) },
                       key.withUnsafeBytes { Data($0) })
    }
}
