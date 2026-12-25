import Foundation
import CryptoKit

/// Four ways into the same key.
///
/// The vault key is wrapped once per slot, and every slot is equal: any one of
/// them opens the vault on its own. That is what makes the passcode, the
/// recovery code, Face ID and the device key independent of each other, and it
/// is why losing one is never losing the vault.
///
/// The device pepper is 32 random bytes in the Keychain, mixed into every KEK.
/// It is not a fifth way in: it is a reason a copied envelope file is useless on
/// another phone, because the pepper never leaves this device.
public enum KeySlotKind: String, Codable, CaseIterable {
    case passcode
    case recovery
    case biometric
    case device
}

public struct KeySlot: Codable, Equatable {
    public var kind: KeySlotKind
    public var salt: Data
    public var iterations: Int
    public var wrapped: Data

    public init(kind: KeySlotKind, salt: Data, iterations: Int, wrapped: Data) {
        self.kind = kind
        self.salt = salt
        self.iterations = iterations
        self.wrapped = wrapped
    }
}

public struct KeySlots: Codable, Equatable {
    public var version: Int
    public var pepperRequired: Bool
    public var slots: [KeySlot]

    public static let currentVersion = 1
    public static let fileName = "key-slots.json"

    public init(version: Int = KeySlots.currentVersion,
                pepperRequired: Bool = true,
                slots: [KeySlot]) {
        self.version = version
        self.pepperRequired = pepperRequired
        self.slots = slots
    }

    public func slot(_ kind: KeySlotKind) -> KeySlot? {
        slots.first { $0.kind == kind }
    }

    public var kinds: [KeySlotKind] { slots.map(\.kind) }
}

public enum KeySlotError: Error, Equatable {
    case missingSlot(KeySlotKind)
    case wrongSecret
    case noPepper
    case corruptFile
    case interrupted
}

public enum KeySlotsCrypto {

    static let aad = Data("pvault-key-slot-v1".utf8)

    /// KEK = HKDF(PBKDF2(secret, salt), salt: salt, info: pepper).
    public static func kek(secret: Data, salt: Data, iterations: Int, pepper: Data?) throws -> SymmetricKey {
        guard let pepper, pepper.count == 32 else { throw KeySlotError.noPepper }
        // The same bound the archive uses: a slot file is on disk and can be
        // edited, and an unbounded count pins the phone before anything checks.
        guard (1...10_000_000).contains(iterations) else { throw KeySlotError.corruptFile }
        let derived = PasscodeHasher.pbkdf2(password: secret,
                                            salt: salt,
                                            iterations: iterations,
                                            keyLength: 32)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: derived),
                                      salt: salt,
                                      info: pepper,
                                      outputByteCount: 32)
    }

    public static func wrap(dek: SymmetricKey,
                            secret: Data,
                            kind: KeySlotKind,
                            iterations: Int = 600_000,
                            pepper: Data) throws -> KeySlot {
        let salt = VaultArchive.randomBytes(16)
        let kek = try kek(secret: secret, salt: salt, iterations: iterations, pepper: pepper)
        let keyBytes = dek.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(keyBytes, using: kek, authenticating: aad)
        guard let combined = sealed.combined else { throw KeySlotError.corruptFile }
        return KeySlot(kind: kind, salt: salt, iterations: iterations, wrapped: combined)
    }

    /// The recovery slot is the recovery file's own wrap: a different AAD and
    /// no pepper, because it has to open on a phone that never had the pepper.
    public static func unwrapRecovery(_ slot: KeySlot, code: String) throws -> SymmetricKey {
        let file = RecoveryKeyFile(salt: slot.salt, iterations: slot.iterations, wrapped: slot.wrapped)
        do {
            return try file.unwrap(code: code)
        } catch {
            throw KeySlotError.wrongSecret
        }
    }

    public static func unwrap(_ slot: KeySlot, secret: Data, pepper: Data?) throws -> SymmetricKey {
        let kek = try kek(secret: secret, salt: slot.salt, iterations: slot.iterations, pepper: pepper)
        do {
            let box = try AES.GCM.SealedBox(combined: slot.wrapped)
            let keyBytes = try AES.GCM.open(box, using: kek, authenticating: aad)
            guard keyBytes.count == 32 else { throw KeySlotError.corruptFile }
            return SymmetricKey(data: keyBytes)
        } catch {
            throw KeySlotError.wrongSecret
        }
    }
}

/// Reads and writes the slot file, and does the one-way migration from the
/// single envelope the app used before.
///
/// The migration never rewrites a media file and never deletes the old envelope
/// before the new file has been read back and opened. If the phone dies in the
/// middle, the old envelope is still the one that opens the vault, and the next
/// launch finishes the job.
public final class KeySlotStore {

    private let fileURL: URL
    private var stagingURL: URL { fileURL.appendingPathExtension("new") }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> KeySlots? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode(KeySlots.self, from: data)
        } catch {
            throw KeySlotError.corruptFile
        }
    }

    /// Writes to a staging file, reads it back, and only then replaces the real
    /// one. A half written slot file would lock the vault forever.
    public func save(_ slots: KeySlots) throws {
        let data = try JSONEncoder().encode(slots)
        try data.write(to: stagingURL, options: .atomic)
        VaultFileProtection.apply(to: stagingURL)
        let readBack = try JSONDecoder().decode(KeySlots.self, from: Data(contentsOf: stagingURL))
        guard readBack == slots else { throw KeySlotError.corruptFile }
        // replaceItemAt needs a file to replace; the first migration has none.
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: fileURL)
        }
        VaultFileProtection.apply(to: fileURL)
    }

    /// The migration itself. `recovery` is the recovery-wrapped key the vault
    /// already has, `biometricSecret` is the random key behind Face ID when one
    /// exists, and `deviceSecret` is made here.
    ///
    /// Returns the slots and whether the vault still needs its old envelope
    /// dropped, so a caller that is interrupted can pick up exactly here.
    public func migrate(dek: SymmetricKey,
                        passcode: String,
                        recovery: RecoveryKeyFile?,
                        biometricSecret: Data?,
                        deviceSecret: Data,
                        pepper: Data,
                        iterations: Int = 600_000) throws -> KeySlots {
        var slots: [KeySlot] = []
        slots.append(try KeySlotsCrypto.wrap(dek: dek,
                                             secret: Data(passcode.utf8),
                                             kind: .passcode,
                                             iterations: iterations,
                                             pepper: pepper))
        // The recovery code is not known here: the slot reuses the wrap that was
        // made when the code was shown, which is the same construction.
        if let recovery {
            slots.append(KeySlot(kind: .recovery,
                                 salt: recovery.salt,
                                 iterations: recovery.iterations,
                                 wrapped: recovery.wrapped))
        }
        if let biometricSecret {
            slots.append(try KeySlotsCrypto.wrap(dek: dek,
                                                 secret: biometricSecret,
                                                 kind: .biometric,
                                                 iterations: iterations,
                                                 pepper: pepper))
        }
        slots.append(try KeySlotsCrypto.wrap(dek: dek,
                                             secret: deviceSecret,
                                             kind: .device,
                                             iterations: iterations,
                                             pepper: pepper))

        let result = KeySlots(slots: slots)
        // Prove every slot opens before the file exists: one unreadable slot is
        // a way in that silently is not there.
        _ = try KeySlotsCrypto.unwrap(try slotOrThrow(result, .passcode),
                                      secret: Data(passcode.utf8),
                                      pepper: pepper)
        if let biometricSecret, let biometric = result.slot(.biometric) {
            _ = try KeySlotsCrypto.unwrap(biometric, secret: biometricSecret, pepper: pepper)
        }
        _ = try KeySlotsCrypto.unwrap(try slotOrThrow(result, .device), secret: deviceSecret, pepper: pepper)
        try save(result)
        return result
    }

    public func slotOrThrow(_ slots: KeySlots, _ kind: KeySlotKind) throws -> KeySlot {
        guard let slot = slots.slot(kind) else { throw KeySlotError.missingSlot(kind) }
        return slot
    }

    /// Leftover staging from a migration that was cut short. Removing it is
    /// safe: it was never the file the app opens.
    public func discardStaging() {
        try? FileManager.default.removeItem(at: stagingURL)
    }

    public func hasStaging() -> Bool {
        FileManager.default.fileExists(atPath: stagingURL.path)
    }
}
