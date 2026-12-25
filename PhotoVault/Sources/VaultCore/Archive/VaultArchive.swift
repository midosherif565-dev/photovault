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
    case invalidEntry
    case duplicateEntry(UUID)
}

public struct ArchiveHeader: Equatable {
    public static let magic = Data([0x50, 0x56, 0x41, 0x52])   // "PVAR"
    /// 1: entries then end of file. 2: entries then a terminator frame, so a
    /// file cut on a frame boundary cannot pass as complete.
    public static let legacyVersion: UInt16 = 1
    public static let currentVersion: UInt16 = 2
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
        guard version == ArchiveHeader.legacyVersion || version == ArchiveHeader.currentVersion else {
            throw VaultArchiveError.unsupportedVersion(version)
        }
        let kdf = bytes[6]
        guard kdf == ArchiveHeader.kdfPBKDF2SHA256 else {
            throw VaultArchiveError.unsupportedKDF(kdf)
        }
        let iterations = UInt32(bytes[7]) << 24 | UInt32(bytes[8]) << 16
            | UInt32(bytes[9]) << 8 | UInt32(bytes[10])
        // Bound attacker-controlled PBKDF2 work before deriving a key. The
        // default is 600k; accepting UInt32.max here would let a crafted file
        // pin the app for hours before authentication can even be checked.
        guard (1...10_000_000).contains(iterations) else { throw VaultArchiveError.badHeader }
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

    public static func sha256Hex(fileAt url: URL) throws -> String {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch { throw VaultArchiveError.ioFailure("could not read \(url.lastPathComponent)") }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let piece = try handle.read(upToCount: VaultArchive.chunkSize), !piece.isEmpty {
            hasher.update(data: piece)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
    private var hasFailed = false

    public private(set) var entryCount = 0
    public private(set) var plaintextBytes = 0

    public init(url: URL,
                password: String,
                iterations: UInt32 = VaultArchive.defaultIterations,
                version: UInt16 = ArchiveHeader.currentVersion) throws {
        guard (1...10_000_000).contains(iterations) else { throw VaultArchiveError.badHeader }
        self.url = url
        let header = ArchiveHeader(version: version, iterations: iterations,
                                   salt: VaultArchive.randomBytes(ArchiveHeader.saltLength),
                                   nonce: VaultArchive.randomBytes(ArchiveHeader.nonceLength))
        self.header = header
        self.key = VaultArchive.deriveKey(password: password, header: header)
        guard FileManager.default.createFile(atPath: url.path, contents: header.encoded()) else {
            throw VaultArchiveError.ioFailure("could not create \(url.lastPathComponent)")
        }
        do {
            self.handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw VaultArchiveError.ioFailure("could not open the archive for writing")
        }
    }

    public func add(_ entry: ArchiveEntry, data: Data) throws {
        guard !finished, !hasFailed else { throw VaultArchiveError.ioFailure("the archive is not writable") }
        guard data.count == entry.size,
              VaultArchive.sha256Hex(data) == entry.sha256.lowercased() else {
            hasFailed = true
            throw VaultArchiveError.entryHashMismatch(entry.path)
        }
        do {
            let line = try ArchiveEntry.encoder.encode(entry)
            // Propagate every write/crypto failure. Silently dropping a failed
            // chunk used to produce a truncated archive that looked successful.
            try append(line)
            try append(Data([0x0A]))
            try append(data)
            entryCount += 1
        } catch {
            hasFailed = true
            throw error
        }
    }

    /// Adds a file without loading it into memory. The manifest must precede
    /// its payload, so the caller supplies a precomputed digest; this method
    /// verifies that digest again while streaming the file into encrypted
    /// archive chunks. A mismatch aborts the archive rather than publishing a
    /// backup whose manifest lies about its contents.
    public func add(_ entry: ArchiveEntry, fileURL: URL) throws {
        guard !finished, !hasFailed else { throw VaultArchiveError.ioFailure("the archive is not writable") }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? -1
            guard size == entry.size, size > 0 else {
                throw VaultArchiveError.entryHashMismatch(entry.path)
            }
            let line = try ArchiveEntry.encoder.encode(entry)
            try append(line)
            try append(Data([0x0A]))

            let input: FileHandle
            do { input = try FileHandle(forReadingFrom: fileURL) }
            catch { throw VaultArchiveError.ioFailure("could not read \(fileURL.lastPathComponent)") }
            defer { try? input.close() }
            var hasher = SHA256()
            var bytesRead = 0
            while let piece = try input.read(upToCount: VaultArchive.chunkSize), !piece.isEmpty {
                bytesRead += piece.count
                hasher.update(data: piece)
                try append(piece)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard bytesRead == entry.size, digest == entry.sha256.lowercased() else {
                throw VaultArchiveError.entryHashMismatch(entry.path)
            }
            entryCount += 1
        } catch {
            hasFailed = true
            throw error
        }
    }

    public func finish() throws {
        guard !finished else { return }
        guard !hasFailed else {
            cancel()
            throw VaultArchiveError.ioFailure("the archive contains an incomplete entry")
        }
        do {
            // The terminator is the last thing in the plaintext stream. A file
            // that ends before it is a file that lost its tail.
            if header.version >= ArchiveHeader.currentVersion {
                var terminator = Data("{\"end\":true,\"entries\":".utf8)
                terminator.append(Data("\(entryCount)}".utf8))
                terminator.append(Data("}\n".utf8))
                try append(terminator)
            }
            if !buffer.isEmpty { try sealChunk() }
            try handle.synchronize()
            try handle.close()
            finished = true
        } catch {
            finished = true
            try? handle.close()
            throw VaultArchiveError.ioFailure("could not finish writing the archive")
        }
    }

    public func cancel() {
        finished = true
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    private func append(_ data: Data) throws {
        buffer.append(data)
        plaintextBytes += data.count
        while buffer.count >= VaultArchive.chunkSize {
            try sealChunk()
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
        do {
            try handle.write(contentsOf: frame)
        } catch {
            throw VaultArchiveError.ioFailure("could not write an encrypted archive chunk")
        }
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
    private var sawTerminator = false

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
                    if !line.isEmpty { throw VaultArchiveError.truncated }
                    // A version 2 archive has to have said it ended.
                    if header.version >= ArchiveHeader.currentVersion && !sawTerminator {
                        throw VaultArchiveError.truncated
                    }
                    return nil
                }
            }
            let byte = plaintext[plaintext.startIndex + offset]
            offset += 1
            if byte == 0x0A { break }
            line.append(byte)
            if line.count > 64 * 1024 { throw VaultArchiveError.badHeader }
        }
        if line.isEmpty { return nil }
        if let text = String(data: line, encoding: .utf8), text.contains("\"end\":true") {
            sawTerminator = true
            return nil
        }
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
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw VaultArchiveError.ioFailure("could not create \(destination.lastPathComponent)")
            }
            VaultFileProtection.apply(to: destination)
            guard let handle = try? FileHandle(forWritingTo: destination) else {
                throw VaultArchiveError.ioFailure("could not write \(destination.lastPathComponent)")
            }
            written = handle
        }
        var completed = false
        defer {
            try? written?.close()
            if !completed, let destination { try? FileManager.default.removeItem(at: destination) }
        }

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
                try written.write(contentsOf: slice)
            } else {
                collected.append(slice)
            }
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == entry.sha256.lowercased() else {
            throw VaultArchiveError.entryHashMismatch(entry.path)
        }
        completed = true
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
                              shouldCancel: () -> Bool = { false },
                              progress: ((Int, Int) -> Void)? = nil) throws -> Int {
        let items = store.items(includeDeleted: false)
        let writer = try VaultArchiveWriter(url: url, password: password, iterations: iterations)
        do {
            for (index, item) in items.enumerated() {
                // A cancelled export removes the half written file instead of
                // leaving a backup that is missing its last films.
                if shouldCancel() {
                    writer.cancel()
                    throw VaultArchiveError.ioFailure("cancelled")
                }
                // Decrypt to a protected temporary file, hash it in bounded
                // chunks, then stream it into the archive. This keeps export
                // memory independent of the size of a 4K video or long clip.
                let plainURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PhotoVault-archive-\(UUID().uuidString).tmp")
                defer { try? FileManager.default.removeItem(at: plainURL) }
                try store.exportMedia(id: item.id, to: plainURL)
                let attributes = try FileManager.default.attributesOfItem(atPath: plainURL.path)
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                let entry = ArchiveEntry(id: item.id,
                                         path: item.mediaFilename,
                                         size: size,
                                         sha256: try sha256Hex(fileAt: plainURL),
                                         capturedAt: item.capturedAt,
                                         importedAt: item.importedAt,
                                         mediaType: item.kind.rawValue,
                                         isFavorite: item.isFavorite,
                                         albums: [],
                                         originalFilename: item.originalFilename,
                                         pixelWidth: item.pixelWidth,
                                         pixelHeight: item.pixelHeight)
                try writer.add(entry, fileURL: plainURL)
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
              !FileManager.default.fileExists(atPath: paths.indexFile.path),
              !FileManager.default.fileExists(atPath: paths.indexFile.appendingPathExtension("bak").path) else {
            throw VaultArchiveError.destinationNotEmpty
        }

        let staging = paths.root.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        VaultFileProtection.applyToDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let reader = try VaultArchiveReader(url: url, password: password)
        var staged: [(ArchiveEntry, URL)] = []
        var seenIDs = Set<UUID>()
        while let entry = try reader.nextEntry() {
            let expectedName = "\(entry.id.uuidString).bin"
            guard entry.path == expectedName, entry.size > 0, entry.pixelWidth >= 0,
                  entry.pixelHeight >= 0, entry.sha256.count == 64,
                  entry.sha256.allSatisfy({ $0.isHexDigit }),
                  VaultMediaKind(rawValue: entry.mediaType) != nil else {
                throw VaultArchiveError.invalidEntry
            }
            guard seenIDs.insert(entry.id).inserted else {
                throw VaultArchiveError.duplicateEntry(entry.id)
            }
            let name = expectedName
            let destination = staging.appendingPathComponent(name)
            try reader.readBody(of: entry, to: destination)
            staged.append((entry, destination))
        }
        guard !staged.isEmpty else { throw VaultArchiveError.truncated }

        // Build the complete encrypted payload and index inside the staging
        // directory first. The live vault is not touched until every entry has
        // passed authentication, hashing, encryption and index persistence.
        let encryptedDirectory = staging.appendingPathComponent("Encrypted", isDirectory: true)
        try FileManager.default.createDirectory(at: encryptedDirectory, withIntermediateDirectories: true)
        VaultFileProtection.applyToDirectory(encryptedDirectory)
        let stagedIndexURL = staging.appendingPathComponent("index.json")
        let stagedIndex = try VaultIndex(fileURL: stagedIndexURL, key: masterKey)
        do {
            for (entry, file) in staged {
                let mediaFilename = "\(entry.id.uuidString).bin"
                let target = encryptedDirectory.appendingPathComponent(mediaFilename)
                let input = try FileHandle(forReadingFrom: file)
                let writer = try ChunkedFileWriter(url: target, itemID: entry.id, masterKey: masterKey)
                do {
                    while let piece = try input.read(upToCount: 1024 * 1024), !piece.isEmpty {
                        try writer.append(piece)
                    }
                    try input.close()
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
                try stagedIndex.add(item)
            }
            try stagedIndex.compact()
            stagedIndex.close()
        } catch {
            stagedIndex.close()
            throw error
        }

        // Commit encrypted media first and the index last. A crash before the
        // index rename leaves only recoverable orphans; an index is never
        // visible while one of its referenced media files is still missing.
        var committedMedia: [URL] = []
        let encryptedFiles = try FileManager.default.contentsOfDirectory(
            at: encryptedDirectory, includingPropertiesForKeys: nil)
        do {
            for source in encryptedFiles {
                let destination = paths.mediaDirectory.appendingPathComponent(source.lastPathComponent)
                try FileManager.default.moveItem(at: source, to: destination)
                VaultFileProtection.apply(to: destination)
                committedMedia.append(destination)
            }
            let stagedBackup = stagedIndexURL.appendingPathExtension("bak")
            if FileManager.default.fileExists(atPath: stagedBackup.path) {
                try FileManager.default.moveItem(at: stagedBackup,
                    to: paths.indexFile.appendingPathExtension("bak"))
            }
            try FileManager.default.moveItem(at: stagedIndexURL, to: paths.indexFile)
            VaultFileProtection.apply(to: paths.indexFile)
        } catch {
            for url in committedMedia { try? FileManager.default.removeItem(at: url) }
            try? FileManager.default.removeItem(at: paths.indexFile)
            try? FileManager.default.removeItem(at: paths.indexFile.appendingPathExtension("bak"))
            throw VaultArchiveError.ioFailure("could not commit the restored vault")
        }
        return staged.count
    }
}
