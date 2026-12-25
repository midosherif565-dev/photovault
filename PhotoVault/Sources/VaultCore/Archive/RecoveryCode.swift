import Foundation
import CryptoKit

/// The code that gets the owner back into a vault whose passcode he forgot,
/// without any account and without any server. It is generated once, shown
/// once, and only its wrapped form is kept on disk beside the vault: if the app
/// is deleted the Keychain goes with it, but the vault directory and this file
/// are what a reinstall can still read.
public enum RecoveryCode {

    /// Crockford base32: no I, L, O or U, so a code read off paper cannot be
    /// mistyped into a different valid code.
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    public static let characterCount = 24          // 120 bits
    public static let groupSize = 4

    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        var out = ""
        for _ in 0..<characterCount {
            let index = Int.random(in: 0..<alphabet.count, using: &generator)
            out.append(alphabet[index])
        }
        return out
    }

    /// Everything a person might type, reduced to the one form the key
    /// derivation uses: upper case, no dashes or spaces, and the look-alikes
    /// folded onto their real characters.
    public static func normalize(_ raw: String) -> String {
        var out = ""
        for character in raw.uppercased() {
            switch character {
            case "0", "O": out.append("0")
            case "1", "I", "L": out.append("1")
            case "U": out.append("V")
            default:
                if alphabet.contains(character) { out.append(character) }
            }
        }
        return out
    }

    public static func formatted(_ code: String) -> String {
        let normalized = normalize(code)
        var groups: [String] = []
        var index = normalized.startIndex
        while index < normalized.endIndex {
            let end = normalized.index(index, offsetBy: groupSize, limitedBy: normalized.endIndex) ?? normalized.endIndex
            groups.append(String(normalized[index..<end]))
            index = end
        }
        return groups.joined(separator: "-")
    }

    public static func isWellFormed(_ raw: String) -> Bool {
        normalize(raw).count == characterCount
    }
}

/// The recovery-wrapped vault key, written to the vault directory as
/// `recovery.json`. Nothing here is usable without the code.
public struct RecoveryKeyFile: Codable, Equatable {
    public var version: Int
    public var salt: Data
    public var iterations: Int
    public var wrapped: Data

    public static let currentVersion = 1
    public static let defaultIterations = 600_000
    public static let fileName = "recovery.json"

    public init(version: Int = RecoveryKeyFile.currentVersion,
                salt: Data,
                iterations: Int,
                wrapped: Data) {
        self.version = version
        self.salt = salt
        self.iterations = iterations
        self.wrapped = wrapped
    }

    static let aad = Data("pvault-recovery-v1".utf8)

    public static func wrap(dek: SymmetricKey, code: String, iterations: Int = RecoveryKeyFile.defaultIterations) throws -> RecoveryKeyFile {
        let normalized = RecoveryCode.normalize(code)
        guard normalized.count == RecoveryCode.characterCount else { throw RecoveryError.badCode }
        let salt = VaultArchive.randomBytes(16)
        let kek = SymmetricKey(data: PasscodeHasher.pbkdf2(password: Data(normalized.utf8),
                                                           salt: salt,
                                                           iterations: iterations,
                                                           keyLength: 32))
        let keyBytes = dek.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(keyBytes, using: kek, authenticating: aad)
        guard let combined = sealed.combined else { throw RecoveryError.wrapFailed }
        return RecoveryKeyFile(salt: salt, iterations: iterations, wrapped: combined)
    }

    public func unwrap(code: String) throws -> SymmetricKey {
        guard (1...10_000_000).contains(iterations) else { throw RecoveryError.badCode }
        let normalized = RecoveryCode.normalize(code)
        guard normalized.count == RecoveryCode.characterCount else { throw RecoveryError.badCode }
        let kek = SymmetricKey(data: PasscodeHasher.pbkdf2(password: Data(normalized.utf8),
                                                           salt: salt,
                                                           iterations: iterations,
                                                           keyLength: 32))
        do {
            let box = try AES.GCM.SealedBox(combined: wrapped)
            let keyBytes = try AES.GCM.open(box, using: kek, authenticating: RecoveryKeyFile.aad)
            return SymmetricKey(data: keyBytes)
        } catch {
            throw RecoveryError.wrongCode
        }
    }

    public func write(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        VaultFileProtection.apply(to: url)
    }

    public static func load(from url: URL) throws -> RecoveryKeyFile? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RecoveryKeyFile.self, from: data)
    }
}

public enum RecoveryError: Error, Equatable {
    case badCode
    case wrongCode
    case wrapFailed
    case notSetUp
}
