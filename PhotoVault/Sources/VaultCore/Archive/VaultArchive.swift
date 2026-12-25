import Foundation
import CryptoKit

/// The `.pvault` archive: one file the owner can put in Files, AirDrop to a new
/// phone, or mail to himself, and open on a device that has never seen this app.
///
/// Layout, byte for byte:
///   header   64 bytes, authenticated as AES-GCM additional data
///             "PVAR" | UInt16 version | UInt8 kdf | UInt32 iterations
///             | 16-byte salt | 12-byte nonce | 8 reserved zero bytes | zero padding
///   body     chunks, each UInt32 big-endian length then AES-GCM ciphertext+tag
///   plain    per entry one JSON line {path,size,sha256,...} then the raw bytes
///
/// The chunk index is mixed into the additional data as well, so a chunk cannot
/// be moved to another position and still authenticate. The header stays part
/// of the same additional data, which is what the format asks for.
public enum VaultArchiveError: Error, Equatable {
    case notAnArchive
    case unsupportedVersion(UInt16)
    case unsupportedKDF(UInt8)
    case badHeader
    case authenticationFailed(Int)
    case truncated
    case entryHashMismatch(String)
    case destinationNotEmpty
    case ioFailure(String)
}

public struct ArchiveHeader: Equatable {
    public static let magic = Data([0x50, 0x56, 0x41, 0x52])   // "PVAR"
    public static let currentVersion: UInt16 = 1
    public static let kdfPBKDF2SHA256: UInt8 = 1
    public static let size = 64
    public static let saltLength = 16
    public static let nonceLength = 12
    public static let reservedLength = 8

    public var version: UInt16
    public var kdf: UInt8
    public var iterations: UInt32
    public var salt: Data
    public var nonce: Data

    public init(version: UInt16 = ArchiveHeader.currentVersion,
                kdf: UInt8 = ArchiveHeader.kdfPBKDF2SHA256,
                iterations: UInt32,
                salt: Data,
                nonce: Data) {
        self.version = version
        self.kdf = kdf
        self.iterations = iterations
        self.salt = salt
        self.nonce = nonce
    }

    /// The exact 64 bytes that go at the front of the file and are fed back in
    /// as additional data on every chunk.
    public func encoded() -> Data {
        var out = Data(capacity: ArchiveHeader.size)
        out.append(ArchiveHeader.magic)
        out.append(UInt8(version >> 8))
        out.append(UInt8(version & 0xFF))
        out.append(kdf)
        out.append(UInt8((iterations >> 24) & 0xFF))
        out.append(UInt8((iterations >> 16) & 0xFF))
        out.append(UInt8((iterations >> 8) & 0xFF))
        out.append(UInt8(iterations & 0xFF))
        out.append(salt.prefix(ArchiveHeader.saltLength))
        out.append(nonce.prefix(ArchiveHeader.nonceLength))
        out.append(Data(count: ArchiveHeader.reservedLength))
        if out.count < ArchiveHeader.size {
            out.append(Data(count: ArchiveHeader.size - out.count))
        }
        return out
    }

    public static func decode(_ data: Data) throws -> ArchiveHeader {
        guard data.count >= ArchiveHeader.size else { throw VaultArchiveError.badHeader }
        let bytes = [UInt8](data.prefix(ArchiveHeader.size))
        guard Data(bytes[0..<4]) == ArchiveHeader.magic else { throw VaultArchiveError.notAnArchive }
        let version = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        guard version == ArchiveHeader.currentVersion else {
            throw VaultArchiveError.unsupportedVersion(version)
        }
        let kdf = bytes[6]
        guard kdf == ArchiveHeader.kdfPBKDF2SHA256 else {
            throw VaultArchiveError.unsupportedKDF(kdf)
        }
        let iterations = UInt32(bytes[7]) << 24 | UInt32(bytes[8]) << 16
            | UInt32(bytes[9]) << 8 | UInt32(bytes[10])
        guard iterations >= 1 else { throw VaultArchiveError.badHeader }
        let salt = Data(bytes[11..<(11 + ArchiveHeader.saltLength)])
        let nonce = Data(bytes[(11 + ArchiveHeader.saltLength)..<(11 + ArchiveHeader.saltLength + ArchiveHeader.nonceLength)])
        return ArchiveHeader(version: version, kdf: kdf, iterations: iterations, salt: salt, nonce: nonce)
    }
}

/// One record in the archive, written as a JSON line before the bytes it
/// describes. Everything needed to rebuild the vault entry for entry.
public struct ArchiveEntry: Codable, Equatable {
    public var id: UUID
    public var path: String
    public var size: Int
    public var sha256: String
    public var capturedAt: Date
    public var importedAt: Date
    public var mediaType: String
    public var isFavorite: Bool
    public var albums: [String]
    public var originalFilename: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(id: UUID,
                path: String,
                size: Int,
                sha256: String,
                capturedAt: Date,
                importedAt: Date,
                mediaType: String,
                isFavorite: Bool,
                albums: [String],
                originalFilename: String,
                pixelWidth: Int,
                pixelHeight: Int) {
        self.id = id
        self.path = path
        self.size = size
        self.sha256 = sha256
        self.capturedAt = capturedAt
        self.importedAt = importedAt
        self.mediaType = mediaType
        self.isFavorite = isFavorite
        self.albums = albums
        self.originalFilename = originalFilename
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

public enum VaultArchive {
    public static let chunkSize = 64 * 1024
    public static let defaultIterations: UInt32 = 600_000

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var out = Data(capacity: count)
        for _ in 0..<count {
            out.append(UInt8.random(in: UInt8.min...UInt8.max, using: &generator))
        }
        return out
    }

    static func additionalData(header: ArchiveHeader, chunk: UInt32) -> Data {
        var data = header.encoded()
        data.append(UInt8((chunk >> 24) & 0xFF))
        data.append(UInt8((chunk >> 16) & 0xFF))
        data.append(UInt8((chunk >> 8) & 0xFF))
        data.append(UInt8(chunk & 0xFF))
        return data
    }

    static func deriveKey(password: String, header: ArchiveHeader) -> SymmetricKey {
        let derived = PasscodeHasher.pbkdf2(password: Data(password.utf8),
                                            salt: header.salt,
                                            iterations: Int(header.iterations),
                                            keyLength: 32)
        return SymmetricKey(data: derived)
    }
}

// MARK: - Writing

public final class VaultArchiveWriter {
    public let url: URL
    public let header: ArchiveHeader
    private let key: SymmetricKey
    private let handle: FileHandle
    private var buffer = Data()
    private var chunkIndex: UInt32 = 0
    private var finished = false

    public private(set) var entryCount = 0
    public private(set) var plaintextBytes = 0

    public init(url: URL, password: String, iterations: UInt32 = VaultArchive.defaultIterations) throws {
        guard iterations >= 1 else { throw VaultArchiveError.badHeader }
        self.url = url
        let header = ArchiveHeader(iterations: iterations,
                                   salt: VaultArchive.randomBytes(ArchiveHeader.saltLength),
                                   nonce: VaultArchive.randomBytes(ArchiveHeader.nonceLength))
        self.header = header
        self.key = VaultArchive.deriveKey(password: password, header: header)
        guard FileManager.default.createFile(atPath: url.path, contents: header.encoded()) else {
            throw VaultArchiveError.ioFailure("could not create \(url.lastPathComponent)")
        }
        do {
            self.handle = try FileHandle(forWritingTo: url)
        } catch {
            throw VaultArchiveError.ioFailure("could not open the archive for writing")
        }
        try handle.seekToEnd()
    }

    public func add(_ entry: ArchiveEntry, data: Data) throws {
        guard !finished else { throw VaultArchiveError.ioFailure("the archive is already closed") }
        guard data.count == entry.size else { throw VaultArchiveError.entryHashMismatch(entry.path) }
        let line = try ArchiveEntry.encoder.encode(entry)
        append(line)
        append(Data([0x0A]))
        append(data)
        entryCount += 1
    }

    public func finish() throws {
        guard !finished else { return }
        finished = true
        if !buffer.isEmpty {
            try sealChunk()
        }
        try? handle.synchronize()
        try? handle.close()
    }

    public func cancel() {
        finished = true
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    private func append(_ data: Data) {
        buffer.append(data)
        plaintextBytes += data.count
        while buffer.count >= VaultArchive.chunkSize {
            try? sealChunk()
        }
    }

    private func sealChunk() throws {
        let size = min(VaultArchive.chunkSize, buffer.count)
        let plain = Data(buffer.prefix(size))
        buffer.removeFirst(size)
        let sealed = try AES.GCM.seal(plain,
                                      using: key,
                                      authenticating: VaultArchive.additionalData(header: header, chunk: chunkIndex))
        guard let combined = sealed.combined else {
            throw VaultArchiveError.ioFailure("could not seal a chunk")
        }
        var frame = Data()
        let length = UInt32(combined.count)
        frame.append(UInt8((length >> 24) & 0xFF))
        frame.append(UInt8((length >> 16) & 0xFF))
        frame.append(UInt8((length >> 8) & 0xFF))
        frame.append(UInt8(length & 0xFF))
        frame.append(combined)
        handle.write(frame)
        chunkIndex += 1
    }
}

// MARK: - Reading

public final class VaultArchiveReader {
    public let header: ArchiveHeader
    private let handle: FileHandle
    private let key: SymmetricKey
    private var chunkIndex: UInt32 = 0
    private var plaintext = Data()
    private var offset = 0

    public init(url: URL, password: String) throws {
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            throw VaultArchiveError.ioFailure("could not open the archive")
        }
        let headerData = try VaultArchiveReader.readExactly(handle, count: ArchiveHeader.size)
        let header = try ArchiveHeader.decode(headerData)
        self.header = header
        self.handle = handle
        self.key = VaultArchive.deriveKey(password: password, header: header)
    }

    deinit { try? handle.close() }

    /// The next entry's manifest line, or nil at a clean end of file.
    public func nextEntry() throws -> ArchiveEntry? {
        var line = Data()
        while true {
            if offset >= plaintext.count {
                guard try loadNextChunk() else {
                    if line.isEmpty { return nil }
                    throw VaultArchiveError.truncated
                }
            }
            let byte = plaintext[plaintext.startIndex + offset]
            offset += 1
            if byte == 0x0A { break }
            line.append(byte)
            if line.count > 64 * 1024 { throw VaultArchiveError.badHeader }
        }
        if line.isEmpty { return nil }
        do {
            return try ArchiveEntry.decoder.decode(ArchiveEntry.self, from: line)
        } catch {
            throw VaultArchiveError.badHeader
        }
    }

    /// Streams the entry's bytes out, verifying the SHA-256 that the manifest
    /// promised. With a destination the bytes go straight to disk, so a long
    /// film never has to sit in memory twice.
    @discardableResult
    public func readBody(of entry: ArchiveEntry, to destination: URL?) throws -> Data {
        var hasher = SHA256()
        var collected = Data()
        var written: FileHandle?
        if let destination {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: destination) else {
                throw VaultArchiveError.ioFailure("could not write \(destination.lastPathComponent)")
            }
            written = handle
        }
        defer { try? written?.close() }

        var remaining = entry.size
        while remaining > 0 {
            if offset >= plaintext.count {
                guard try loadNextChunk() else { throw VaultArchiveError.truncated }
            }
            let take = min(remaining, plaintext.count - offset)
            let slice = plaintext.subdata(in: (plaintext.startIndex + offset)..<(plaintext.startIndex + offset + take))
            offset += take
            remaining -= take
            hasher.update(data: slice)
            if let written {
                written.write(slice)
            } else {
                collected.append(slice)
            }
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == entry.sha256.lowercased() else {
            throw VaultArchiveError.entryHashMismatch(entry.path)
        }
        return collected
    }

    private func loadNextChunk() throws -> Bool {
        let lengthData = try VaultArchiveReader.readUpTo(handle, count: 4) ?? Data()
        if lengthData.isEmpty { return false }
        guard lengthData.count == 4 else { throw VaultArchiveError.truncated }
        let bytes = [UInt8](lengthData)
        let length: Int = Int(bytes[0]) * 16_777_216 + Int(bytes[1]) * 65_536 + Int(bytes[2]) * 256 + Int(bytes[3])
        guard length > 16, length <= VaultArchive.chunkSize + 64 else {
            throw VaultArchiveError.truncated
        }
        let body = try VaultArchiveReader.readExactly(handle, count: length)
        do {
            let box = try AES.GCM.SealedBox(combined: body)
            plaintext = try AES.GCM.open(box,
                                         using: key,
                                         authenticating: VaultArchive.additionalData(header: header, chunk: chunkIndex))
        } catch {
            throw VaultArchiveError.authenticationFailed(Int(chunkIndex))
        }
        chunkIndex += 1
        offset = 0
        return true
    }

    static func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
        guard let data = try readUpTo(handle, count: count), data.count == count else {
            throw VaultArchiveError.truncated
        }
        return data
    }

    static func readUpTo(_ handle: FileHandle, count: Int) throws -> Data? {
        var collected = Data()
        while collected.count < count {
            guard let piece = try handle.read(upToCount: count - collected.count), !piece.isEmpty else {
                break
            }
            collected.append(piece)
        }
        return collected
    }
}

// MARK: - Export and import against a vault on disk

extension VaultArchive {

    /// Writes the whole vault into one archive. Media goes out decrypted and is
    /// re-encrypted on the way back in, so the file opens on a phone whose
    /// Keychain has never held this vault's key.
    @discardableResult
    public static func export(store: VaultStore,
                              password: String,
                              to url: URL,
                              iterations: UInt32 = VaultArchive.defaultIterations,
                              progress: ((Int, Int) -> Void)? = nil) throws -> Int {
        let items = store.items(includeDeleted: false)
        let writer = try VaultArchiveWriter(url: url, password: password, iterations: iterations)
        do {
            for (index, item) in items.enumerated() {
                let plain = try store.readMedia(id: item.id)
                let entry = ArchiveEntry(id: item.id,
                                         path: item.mediaFilename,
                                         size: plain.count,
                                         sha256: sha256Hex(plain),
                                         capturedAt: item.capturedAt,
                                         importedAt: item.importedAt,
                                         mediaType: item.kind.rawValue,
                                         isFavorite: item.isFavorite,
                                         albums: [],
                                         originalFilename: item.originalFilename,
                                         pixelWidth: item.pixelWidth,
                                         pixelHeight: item.pixelHeight)
                try writer.add(entry, data: plain)
                progress?(index + 1, items.count)
            }
            try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
        return writer.entryCount
    }

    /// Rebuilds a vault from an archive. Everything is decrypted and hashed into
    /// a staging directory first; the vault directory is only touched once every
    /// entry has passed its tag and its SHA-256. A refusal leaves nothing behind.
    @discardableResult
    public static func importArchive(at url: URL,
                                     password: String,
                                     into paths: VaultPaths,
                                     masterKey: SymmetricKey) throws -> Int {
        try paths.prepare()
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: paths.mediaDirectory.path)) ?? []
        guard existing.isEmpty,
              !FileManager.default.fileExists(atPath: paths.indexFile.path) else {
            throw VaultArchiveError.destinationNotEmpty
        }

        let staging = paths.root.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let reader = try VaultArchiveReader(url: url, password: password)
        var staged: [(ArchiveEntry, URL)] = []
        while let entry = try reader.nextEntry() {
            let name = (entry.path as NSString).lastPathComponent
            guard !name.isEmpty, !name.contains("/") else { throw VaultArchiveError.badHeader }
            let destination = staging.appendingPathComponent(name)
            try reader.readBody(of: entry, to: destination)
            staged.append((entry, destination))
        }
        guard !staged.isEmpty else { throw VaultArchiveError.truncated }

        // The staged bytes are plaintext: they are encrypted again here with the
        // key of the vault they are arriving in, keeping the original id so the
        // library looks the same as the one that left.
        let index = try VaultIndex(fileURL: paths.indexFile, key: masterKey)
        do {
            for (entry, file) in staged {
                let mediaFilename = entry.id.uuidString + ".bin"
                let target = paths.mediaDirectory.appendingPathComponent(mediaFilename)
                try? FileManager.default.removeItem(at: target)
                let input = try FileHandle(forReadingFrom: file)
                let writer = try ChunkedFileWriter(url: target, itemID: entry.id, masterKey: masterKey)
                do {
                    while let piece = try input.read(upToCount: 1024 * 1024), !piece.isEmpty {
                        try writer.append(piece)
                    }
                    try? input.close()
                    try writer.finish()
                } catch {
                    writer.cancel()
                    try? input.close()
                    throw error
                }
                let item = VaultItem(id: entry.id,
                                     kind: VaultMediaKind(rawValue: entry.mediaType) ?? .photo,
                                     capturedAt: entry.capturedAt,
                                     importedAt: entry.importedAt,
                                     originalFilename: entry.originalFilename,
                                     byteSize: entry.size,
                                     pixelWidth: entry.pixelWidth,
                                     pixelHeight: entry.pixelHeight,
                                     isFavorite: entry.isFavorite,
                                     deletedAt: nil,
                                     mediaFilename: mediaFilename,
                                     thumbFilename: nil,
                                     sourceIdentifier: nil)
                try index.add(item)
            }
        } catch {
            index.close()
            throw error
        }
        index.close()
        return staged.count
    }
}
