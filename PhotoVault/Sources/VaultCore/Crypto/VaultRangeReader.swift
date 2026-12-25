import Foundation
import CryptoKit

/// Serves any byte range of a vault file without decrypting the whole thing.
///
/// This is what lets a two hour film play straight out of the vault: the player
/// asks for the moov atom, then for the bytes it needs next, and each request
/// costs one chunk decrypt instead of a full decrypt to a temporary file.
///
/// The chunk table is read once at open by walking the length prefixes; payloads
/// are only touched when a range asks for them.
public final class VaultRangeReader {

    public enum RangeError: Error, Equatable {
        case cannotOpen
        case legacyFormat
        case corrupt
        case outOfBounds
    }

    private struct Chunk {
        var plaintextStart: Int64
        var fileOffset: Int64
        var payloadLength: Int
        var plaintextLength: Int
    }

    private let handle: FileHandle
    private let contentKey: SymmetricKey
    private let itemID: UUID
    private let noncePrefix: Data
    private var chunks: [Chunk] = []
    private let mutex = NSLock()

    public private(set) var plaintextLength: Int64 = 0
    public var chunkCount: Int { chunks.count }
    public var fileFormatVersion: UInt8

    public init(url: URL, itemID: UUID, masterKey: SymmetricKey) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw RangeError.cannotOpen
        }
        self.handle = handle
        self.itemID = itemID

        let version = try VaultFileFormat.readExactly(handle, count: 1)
        guard let first = version.first else { throw RangeError.corrupt }
        self.fileFormatVersion = first
        // Version 1 is one envelope: it has to be read whole, so this reader
        // cannot serve it. The caller falls back to the old path.
        guard first == VaultFileFormat.chunkedVersion else { throw RangeError.legacyFormat }

        let prefix = try VaultFileFormat.readExactly(handle, count: VaultFileFormat.noncePrefixLength)
        self.noncePrefix = prefix
        let lengthData = try VaultFileFormat.readExactly(handle, count: 2)
        let wrappedLength = Int(lengthData[lengthData.startIndex]) << 8 | Int(lengthData[lengthData.startIndex + 1])
        guard wrappedLength > 0, wrappedLength <= 4096 else { throw RangeError.corrupt }
        let wrapped = try VaultFileFormat.readExactly(handle, count: wrappedLength)
        do {
            let keyBytes = try VaultCipher().open(wrapped,
                                                  using: masterKey,
                                                  authenticating: VaultFileFormat.keyAAD(itemID: itemID))
            guard keyBytes.count == VaultFileFormat.contentKeyLength else { throw RangeError.corrupt }
            self.contentKey = SymmetricKey(data: keyBytes)
        } catch {
            throw RangeError.corrupt
        }

        try buildChunkTable()
    }

    deinit { try? handle.close() }

    /// Walks the length prefixes only: no payload is read, so this is a few
    /// seeks per chunk and no crypto at all.
    private func buildChunkTable() throws {
        var cursor = Int64(try handle.offset())
        var plaintextCursor: Int64 = 0
        while true {
            try handle.seek(toOffset: UInt64(cursor))
            guard let lengthData = try VaultFileFormat.readUpTo(handle, count: 4) else { break }
            guard lengthData.count == 4 else { throw RangeError.corrupt }
            let payloadLength = Int(VaultFileFormat.uint32(lengthData))
            guard payloadLength > VaultFileFormat.tagLength,
                  payloadLength <= VaultFileFormat.defaultChunkSize * 4 else {
                throw RangeError.corrupt
            }
            let plainLength = payloadLength - VaultFileFormat.tagLength
            chunks.append(Chunk(plaintextStart: plaintextCursor,
                                fileOffset: cursor + 4,
                                payloadLength: payloadLength,
                                plaintextLength: plainLength))
            plaintextCursor += Int64(plainLength)
            cursor += 4 + Int64(payloadLength)
        }
        plaintextLength = plaintextCursor
    }

    /// The bytes AVFoundation asked for. A range that runs past the end is
    /// clamped, because the player regularly asks for a little more than the
    /// file holds.
    public func read(offset: Int64, length: Int) throws -> Data {
        mutex.lock()
        defer { mutex.unlock() }
        guard offset >= 0, length > 0, offset < plaintextLength else { throw RangeError.outOfBounds }
        let end = min(offset + Int64(length), plaintextLength)
        var output = Data()
        output.reserveCapacity(Int(end - offset))

        var index = chunkIndex(containing: offset)
        while index < chunks.count {
            let chunk = chunks[index]
            let chunkEnd = chunk.plaintextStart + Int64(chunk.plaintextLength)
            if chunk.plaintextStart >= end { break }
            let plain = try decryptChunk(at: index)
            let from = max(offset, chunk.plaintextStart) - chunk.plaintextStart
            let to = min(end, chunkEnd) - chunk.plaintextStart
            guard from < to else { break }
            output.append(plain.subdata(in: Int(from)..<Int(to)))
            if chunkEnd >= end { break }
            index += 1
        }
        return output
    }

    private func chunkIndex(containing offset: Int64) -> Int {
        var low = 0
        var high = chunks.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if chunks[mid].plaintextStart <= offset {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    private func decryptChunk(at index: Int) throws -> Data {
        let chunk = chunks[index]
        try handle.seek(toOffset: UInt64(chunk.fileOffset))
        let payload = try VaultFileFormat.readExactly(handle, count: chunk.payloadLength)
        let tag = payload.suffix(VaultFileFormat.tagLength)
        let ciphertext = payload.prefix(payload.count - VaultFileFormat.tagLength)
        let nonce = try VaultFileFormat.nonce(prefix: noncePrefix, counter: UInt64(index))
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box,
                                    using: contentKey,
                                    authenticating: VaultFileFormat.chunkAAD(itemID: itemID, counter: UInt64(index)))
        } catch {
            throw RangeError.corrupt
        }
    }
}
