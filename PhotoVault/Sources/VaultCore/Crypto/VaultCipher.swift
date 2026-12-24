import Foundation
import CryptoKit

/// AES-GCM with a versioned envelope: one byte of format version, then the
/// nonce, the ciphertext and the authentication tag.
public struct VaultCipher {

    public enum CipherError: Error, Equatable {
        case unsupportedVersion
        case malformedEnvelope
        case authenticationFailed
    }

    public static let envelopeVersion: UInt8 = 1

    public init() {}

    public func seal(_ plaintext: Data, using key: SymmetricKey, authenticating aad: Data = Data()) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw CipherError.malformedEnvelope }
        var envelope = Data()
        envelope.append(VaultCipher.envelopeVersion)
        envelope.append(combined)
        return envelope
    }

    public func open(_ envelope: Data, using key: SymmetricKey, authenticating aad: Data = Data()) throws -> Data {
        guard !envelope.isEmpty else { throw CipherError.malformedEnvelope }
        guard envelope[envelope.startIndex] == VaultCipher.envelopeVersion else {
            throw CipherError.unsupportedVersion
        }
        let body = Data(envelope.dropFirst())
        guard !body.isEmpty else { throw CipherError.malformedEnvelope }
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: body)
        } catch {
            throw CipherError.malformedEnvelope
        }
        do {
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw CipherError.authenticationFailed
        }
    }

    public static func randomKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }
}
