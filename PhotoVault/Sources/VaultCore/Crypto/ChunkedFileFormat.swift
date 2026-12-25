import Foundation
import CryptoKit

public enum VaultFileError: Error, Equatable {
    case cannotOpenForReading
    case cannotOpenForWriting
    case unsupportedVersion
    case truncated
    case corruptChunk
    case chunkTooLarge
    case keyUnwrapFailed
}

/// The on-disk shape of a vault file.
///
/// Version 1 is the original: the whole file is one AES-GCM envelope, which has
/// to be read into memory in one piece. Version 2 is what every new import
/// writes: a small header, then the file cut into 1 MiB chunks, each encrypted
/// on its own with a per-file content key. The content key is the only thing the
/// master key protects, so a 4 GB video costs one small unwrap and a walk over
/// the chunks instead of one giant allocation.
///
///   version            1 byte   (2)
///   nonce prefix       12 bytes
///   wrapped key length 2 bytes  big endian
///   wrapped key        n bytes  (version 1 envelope of the 32 byte content key)
///   then, repeated:    chunk length 4 bytes big endian, then ciphertext + tag
public enum VaultFileFormat {
    public static let legacyVersion: UInt8 = 1
    public static let chunkedVersion: UInt8 = 2
    /// 3 adds a terminator frame after the last chunk: without it a file cut on
    /// a chunk boundary authenticates every chunk it still has and reads as a
    /// shorter but valid file.
    public static let terminatedVersion: UInt8 = 3
    public static let terminatorMagic = Data("PVET".utf8)
    public static let defaultChunkSize = 1024 * 1024
    public static let noncePrefixLength = 12
    public static let contentKeyLength = 32
    public static let tagLength = 16

    public static func uuidBytes(_ identifier: UUID) -> Data {
        var uuid = identifier.uuid
        return withUnsafeBytes(of: &uuid) { Data($0) }
    }

    public static func keyAAD(itemID: UUID) -> Data {
        uuidBytes(itemID)
    }

    public static func chunkAAD(itemID: UUID, counter: UInt64) -> Data {
        var data = uuidBytes(itemID)
        var value = counter.bigEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        return data
    }

    /// The nonce for chunk n is the file's random prefix with the counter mixed
    /// into its last eight bytes, so two chunks of the same file never share a
    /// nonce and neither do two files.
    public static func nonce(prefix: Data, counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = [UInt8](prefix)
        guard bytes.count == noncePrefixLength else { throw VaultFileError.corruptChunk }
        var value = counter.bigEndian
        withUnsafeBytes(of: &value) { raw in
            for index in 0..<8 {
                bytes[4 + index] ^= raw[index]
            }
        }
        do {
            return try AES.GCM.Nonce(data: Data(bytes))
        } catch {
            throw VaultFileError.corruptChunk
        }
    }

    public static func version(ofFileAt url: URL) throws -> UInt8 {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw VaultFileError.cannotOpenForReading
        }
        defer { try? handle.close() }
        guard let first = try handle.read(upToCount: 1), let byte = first.first else {
            throw VaultFileError.truncated
        }
        return byte
    }

    static func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
        guard let data = try readUpTo(handle, count: count) else { throw VaultFileError.truncated }
        return data
    }

    static func readUpTo(_ handle: FileHandle, count: Int) throws -> Data? {
        var collected = Data()
        while collected.count < count {
            let piece = try handle.read(upToCount: count - collected.count)
            guard let piece = piece, !piece.isEmpty else {
                if collected.isEmpty { return nil }
                throw VaultFileError.truncated
            }
            collected.append(piece)
        }
        return collected
    }

    static func bigEndianBytes(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    static func bigEndianBytes(_ value: UInt16) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    static func uint32(_ data: Data) -> UInt32 {
        var value: UInt32 = 0
        for byte in data.prefix(4) {
            value = (value << 8) | UInt32(byte)
        }
        return value
    }
}

/// Writes a version 2 file one chunk at a time. Nothing bigger than one chunk
/// plus its tag is ever held in memory.
public final class ChunkedFileWriter {
    private let handle: FileHandle
    private let contentKey: SymmetricKey
    private let itemID: UUID
    private let noncePrefix: Data
    private var counter: UInt64 = 0
    private var closed = false

    public private(set) var plaintextBytesWritten = 0
    /// The most bytes this writer held in memory at any one moment: one chunk
    /// plus its tag, whatever the size of the file. A deterministic number a
    /// test can hold to, unlike a resident-set reading.
    public private(set) var peakBytesHeld = 0

    public init(url: URL, itemID: UUID, masterKey: SymmetricKey) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw VaultFileError.cannotOpenForWriting
        }
        self.handle = handle
        self.itemID = itemID

        var generator = SystemRandomNumberGenerator()
        var keyBytes = Data(count: VaultFileFormat.contentKeyLength)
        for index in 0..<keyBytes.count {
            keyBytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        var prefix = Data(count: VaultFileFormat.noncePrefixLength)
        for index in 0..<prefix.count {
            prefix[index] = UInt8.random(in: 0...255, using: &generator)
        }
        self.contentKey = SymmetricKey(data: keyBytes)
        self.noncePrefix = prefix

        let wrapped = try VaultCipher().seal(keyBytes,
                                            using: masterKey,
                                            authenticating: VaultFileFormat.keyAAD(itemID: itemID))
        guard wrapped.count <= Int(UInt16.max) else { throw VaultFileError.keyUnwrapFailed }

        var header = Data()
        header.append(VaultFileFormat.chunkedVersion)
        header.append(prefix)
        header.append(VaultFileFormat.bigEndianBytes(UInt16(wrapped.count)))
        header.append(wrapped)
        try handle.write(contentsOf: header)
    }

    public func append(_ chunk: Data) throws {
        guard !chunk.isEmpty else { return }
        let nonce = try VaultFileFormat.nonce(prefix: noncePrefix, counter: counter)
        let sealed = try AES.GCM.seal(chunk,
                                      using: contentKey,
                                      nonce: nonce,
                                      authenticating: VaultFileFormat.chunkAAD(itemID: itemID, counter: counter))
        var payload = sealed.ciphertext
        payload.append(sealed.tag)
        guard payload.count <= Int(UInt32.max) else { throw VaultFileError.chunkTooLarge }
        peakBytesHeld = max(peakBytesHeld, payload.count)
        try handle.write(contentsOf: VaultFileFormat.bigEndianBytes(UInt32(payload.count)))
        try handle.write(contentsOf: payload)
        counter += 1
        plaintextBytesWritten += chunk.count
    }

    /// The last frame: magic, the plaintext length and the chunk count, sealed
    /// with the next counter so it cannot be swapped with a chunk.
    private func writeTerminator() throws {
        var payload = VaultFileFormat.terminatorMagic
        var total = UInt64(plaintextBytesWritten).bigEndian
        withUnsafeBytes(of: &total) { payload.append(contentsOf: $0) }
        var count = UInt32(counter).bigEndian
        withUnsafeBytes(of: &count) { payload.append(contentsOf: $0) }
        let nonce = try VaultFileFormat.nonce(prefix: noncePrefix, counter: counter)
        let sealed = try AES.GCM.seal(payload,
                                      using: contentKey,
                                      nonce: nonce,
                                      authenticating: VaultFileFormat.chunkAAD(itemID: itemID, counter: counter))
        guard let combined = sealed.combined else { throw VaultFileError.corruptChunk }
        var frame = VaultFileFormat.bigEndianBytes(UInt32(combined.count))
        frame.append(combined)
        handle.write(frame)
        counter += 1
    }

    public func finish() throws {
        guard !closed else { return }
        closed = true
        try handle.synchronize()
        try handle.close()
    }

    public func cancel() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    /// A writer dropped without finish or cancel still owns an open handle;
    /// close it rather than leaking the descriptor until process death.
    deinit {
        cancel()
    }
}

/// Reads a version 2 file one chunk at a time, verifying each chunk before it
/// is handed back. A chunk that was altered, moved or copied from another item
/// fails its tag and stops the read.
public final class ChunkedFileReader {
    private let handle: FileHandle
    private let contentKey: SymmetricKey
    private let itemID: UUID
    private let noncePrefix: Data
    private var counter: UInt64 = 0
    private var closed = false
    private var fileVersion: UInt8 = VaultFileFormat.chunkedVersion
    private var sawTerminator = false
    /// The most bytes the reader held at one moment: one ciphertext chunk and
    /// the plaintext it decoded to, never the file.
    public private(set) var peakBytesHeld = 0

    public init(url: URL, itemID: UUID, masterKey: SymmetricKey) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw VaultFileError.cannotOpenForReading
        }
        self.handle = handle
        self.itemID = itemID

        let versionData = try VaultFileFormat.readExactly(handle, count: 1)
        guard let version = versionData.first,
              version == VaultFileFormat.chunkedVersion
                || version == VaultFileFormat.terminatedVersion else {
            throw VaultFileError.unsupportedVersion
        }
        self.fileVersion = version
        let prefix = try VaultFileFormat.readExactly(handle, count: VaultFileFormat.noncePrefixLength)
        let lengthData = try VaultFileFormat.readExactly(handle, count: 2)
        let length = Int(lengthData[lengthData.startIndex]) << 8 | Int(lengthData[lengthData.startIndex + 1])
        guard length > 0, length <= 4096 else { throw VaultFileError.corruptChunk }
        let wrapped = try VaultFileFormat.readExactly(handle, count: length)

        let keyBytes: Data
        do {
            keyBytes = try VaultCipher().open(wrapped,
                                              using: masterKey,
                                              authenticating: VaultFileFormat.keyAAD(itemID: itemID))
        } catch {
            throw VaultFileError.keyUnwrapFailed
        }
        guard keyBytes.count == VaultFileFormat.contentKeyLength else {
            throw VaultFileError.unsupportedVersion
        }
        self.contentKey = SymmetricKey(data: keyBytes)
        self.noncePrefix = prefix
    }

    /// nil means the file ended cleanly at a chunk boundary.
    public func nextChunk() throws -> Data? {
        guard let lengthData = try VaultFileFormat.readUpTo(handle, count: 4) else {
            // A version 3 file has to have said it ended.
            if fileVersion == VaultFileFormat.terminatedVersion && !sawTerminator {
                throw VaultFileError.truncated
            }
            return nil
        }
        let length = Int(VaultFileFormat.uint32(lengthData))
        guard length >= VaultFileFormat.tagLength + 1,
              length <= VaultFileFormat.defaultChunkSize * 4 else {
            throw VaultFileError.corruptChunk
        }
        let payload = try VaultFileFormat.readExactly(handle, count: length)
        peakBytesHeld = max(peakBytesHeld, payload.count)
        let tag = payload.suffix(VaultFileFormat.tagLength)
        let ciphertext = payload.prefix(length - VaultFileFormat.tagLength)
        let nonce = try VaultFileFormat.nonce(prefix: noncePrefix, counter: counter)
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw VaultFileError.corruptChunk
        }
        let plain: Data
        do {
            plain = try AES.GCM.open(box,
                                     using: contentKey,
                                     authenticating: VaultFileFormat.chunkAAD(itemID: itemID, counter: counter))
        } catch {
            throw VaultFileError.corruptChunk
        }
        if fileVersion == VaultFileFormat.terminatedVersion,
           plain.count == VaultFileFormat.terminatorMagic.count + 12,
           plain.prefix(VaultFileFormat.terminatorMagic.count) == VaultFileFormat.terminatorMagic {
            sawTerminator = true
            counter += 1
            return nil
        }
        counter += 1
        return plain
    }

    public func close() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    deinit {
        close()
    }
}
