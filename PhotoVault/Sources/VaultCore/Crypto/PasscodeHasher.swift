import Foundation
import CryptoKit

/// Turns a passcode into a slow, salted hash, and checks a passcode against one.
///
/// PBKDF2-HMAC-SHA256 is built here on top of CryptoKit's HMAC instead of being
/// pulled in through CommonCrypto, so the same code runs in the app and in the
/// tests with nothing platform specific in it.
public struct PasscodeHasher {

    public struct Record: Codable, Equatable {
        public var salt: Data
        public var iterations: Int
        public var hash: Data

        public init(salt: Data, iterations: Int, hash: Data) {
            self.salt = salt
            self.iterations = iterations
            self.hash = hash
        }
    }

    public enum HasherError: Error, Equatable {
        case emptyPasscode
        case invalidIterations
    }

    /// Cost for a real passcode. A short numeric code only has ten thousand
    /// candidates per digit, so the hash has to be the expensive part: one
    /// million rounds puts a full sweep of the keyspace out of reach of a phone
    /// and keeps a single unlock to about a second.
    public static let defaultIterations = 1_000_000
    public static let saltLength = 32
    public static let hashLength = 32

    public static func makeRecord(passcode: String,
                                  iterations: Int = PasscodeHasher.defaultIterations,
                                  salt: Data? = nil) throws -> Record {
        guard !passcode.isEmpty else { throw HasherError.emptyPasscode }
        guard iterations > 0 else { throw HasherError.invalidIterations }
        let usedSalt = salt ?? randomSalt()
        let hash = derive(passcode: passcode, salt: usedSalt, iterations: iterations, length: hashLength)
        return Record(salt: usedSalt, iterations: iterations, hash: hash)
    }

    public static func verify(passcode: String, record: Record) -> Bool {
        // A record whose hash is shorter than a full digest cannot have come
        // from this hasher. Deriving to the stored length instead would compare
        // a one byte guess against a one byte hash, which a wrong code passes
        // one time in 256.
        guard !passcode.isEmpty,
              record.iterations > 0,
              !record.salt.isEmpty,
              record.hash.count >= PasscodeHasher.hashLength else {
            return false
        }
        let candidate = derive(passcode: passcode,
                               salt: record.salt,
                               iterations: record.iterations,
                               length: record.hash.count)
        return constantTimeEquals(candidate, record.hash)
    }

    public static func randomSalt() -> Data {
        var generator = SystemRandomNumberGenerator()
        var data = Data(count: saltLength)
        for index in 0..<data.count {
            data[index] = UInt8.random(in: 0...255, using: &generator)
        }
        return data
    }

    public static func derive(passcode: String, salt: Data, iterations: Int, length: Int) -> Data {
        pbkdf2(password: Data(passcode.utf8), salt: salt, iterations: iterations, keyLength: length)
    }

    /// RFC 8018 PBKDF2 with HMAC-SHA256 as the pseudorandom function.
    public static func pbkdf2(password: Data, salt: Data, iterations: Int, keyLength: Int) -> Data {
        guard keyLength > 0 else { return Data() }
        let rounds = max(1, iterations)
        let key = SymmetricKey(data: password)
        var output = Data()
        var blockIndex: UInt32 = 1
        while output.count < keyLength {
            var blockSalt = salt
            blockSalt.append(UInt8((blockIndex >> 24) & 0xFF))
            blockSalt.append(UInt8((blockIndex >> 16) & 0xFF))
            blockSalt.append(UInt8((blockIndex >> 8) & 0xFF))
            blockSalt.append(UInt8(blockIndex & 0xFF))
            var current = Data(HMAC<SHA256>.authenticationCode(for: blockSalt, using: key))
            var accumulated = current
            var round = 1
            while round < rounds {
                current = Data(HMAC<SHA256>.authenticationCode(for: current, using: key))
                for index in 0..<accumulated.count {
                    accumulated[index] ^= current[index]
                }
                round += 1
            }
            output.append(accumulated)
            blockIndex += 1
        }
        return Data(output.prefix(keyLength))
    }

    public static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<lhs.count {
            difference |= lhs[index] ^ rhs[index]
        }
        return difference == 0
    }
}
