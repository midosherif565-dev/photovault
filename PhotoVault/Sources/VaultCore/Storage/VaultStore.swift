import Foundation
import CryptoKit

/// Everything that touches the encrypted files: import, read back, favourite,
/// delete, restore, purge.
///
/// Bytes move through here in chunks. Import reads the source a megabyte at a
/// time and writes one encrypted chunk at a time; reading back and exporting do
/// the same in reverse. The only lock in this class guards the index, so a
/// large import never blocks a lookup and a lookup never waits on a 4 GB video.
public final class VaultStore {

    public enum StoreError: Error, Equatable {
        case emptyMedia
        case itemNotFound
        case mediaFileMissing
        case notInRecentlyDeleted
        case cannotReadSource
    }

    public let paths: VaultPaths
    public let index: VaultIndex

    private let cipher: VaultCipher
    private let key: SymmetricKey
    private let fileManager: FileManager
    private let now: () -> Date
    private let indexLock = NSLock()

    /// How much plaintext goes into one encrypted chunk.
    public var chunkSize: Int = VaultFileFormat.defaultChunkSize

    /// How long a deleted item stays recoverable before it is purged for good.
    public var recentlyDeletedRetention: TimeInterval = 30 * 24 * 60 * 60

    public init(paths: VaultPaths,
                index: VaultIndex,
                key: SymmetricKey,
                cipher: VaultCipher = VaultCipher(),
                fileManager: FileManager = .default,
                now: @escaping () -> Date = Date.init) throws {
        self.paths = paths
        self.index = index
        self.key = key
        self.cipher = cipher
        self.fileManager = fileManager
        self.now = now
        try paths.prepare()
    }

    // MARK: - Import

    /// Encrypts a file into the vault without ever holding it in memory.
    @discardableResult
    public func importFile(at sourceURL: URL,
                           kind: VaultMediaKind,
                           originalFilename: String,
                           capturedAt: Date,
                           pixelWidth: Int = 0,
                           pixelHeight: Int = 0,
                           thumbnail: Data? = nil,
                           sourceIdentifier: String? = nil) throws -> VaultItem {
        let attributes = try? fileManager.attributesOfItem(atPath: sourceURL.path)
        let byteSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard byteSize > 0 else { throw StoreError.emptyMedia }
        guard let input = try? FileHandle(forReadingFrom: sourceURL) else {
            throw StoreError.cannotReadSource
        }
        defer { try? input.close() }

        let identifier = UUID()
        let mediaFilename = identifier.uuidString + ".bin"
        let mediaURL = paths.mediaDirectory.appendingPathComponent(mediaFilename, isDirectory: false)

        let writer = try ChunkedFileWriter(url: mediaURL, itemID: identifier, masterKey: key)
        do {
            while true {
                let piece = try input.read(upToCount: chunkSize)
                guard let piece = piece, !piece.isEmpty else { break }
                try writer.append(piece)
            }
            try writer.finish()
        } catch {
            writer.cancel()
            try? fileManager.removeItem(at: mediaURL)
            throw error
        }

        var thumbFilename: String?
        if let thumbnail = thumbnail, !thumbnail.isEmpty {
            let name = identifier.uuidString + ".thumb"
            let thumbURL = paths.thumbnailDirectory.appendingPathComponent(name, isDirectory: false)
            do {
                let thumbWriter = try ChunkedFileWriter(url: thumbURL, itemID: identifier, masterKey: key)
                try thumbWriter.append(thumbnail)
                try thumbWriter.finish()
                thumbFilename = name
            } catch {
                try? fileManager.removeItem(at: mediaURL)
                try? fileManager.removeItem(at: thumbURL)
                throw error
            }
        }

        let item = VaultItem(id: identifier,
                             kind: kind,
                             capturedAt: capturedAt,
                             importedAt: now(),
                             originalFilename: originalFilename,
                             byteSize: byteSize,
                             pixelWidth: pixelWidth,
                             pixelHeight: pixelHeight,
                             mediaFilename: mediaFilename,
                             thumbFilename: thumbFilename,
                             sourceIdentifier: sourceIdentifier)
        do {
            try withIndexLock { try index.add(item) }
        } catch {
            try? fileManager.removeItem(at: mediaURL)
            if let thumbFilename = thumbFilename {
                try? fileManager.removeItem(at: paths.thumbnailDirectory.appendingPathComponent(thumbFilename))
            }
            throw error
        }
        return item
    }

    /// A thin wrapper for small payloads: it writes the bytes to a temporary
    /// file and imports that, so there is only one import path to trust.
    @discardableResult
    public func importMedia(_ data: Data,
                            kind: VaultMediaKind,
                            originalFilename: String,
                            capturedAt: Date,
                            pixelWidth: Int = 0,
                            pixelHeight: Int = 0,
                            thumbnail: Data? = nil,
                            sourceIdentifier: String? = nil) throws -> VaultItem {
        guard !data.isEmpty else { throw StoreError.emptyMedia }
        let temporaryURL = fileManager.temporaryDirectory
            .appendingPathComponent("vault-import-" + UUID().uuidString)
        try data.write(to: temporaryURL, options: .atomic)
        defer { try? fileManager.removeItem(at: temporaryURL) }
        return try importFile(at: temporaryURL,
                              kind: kind,
                              originalFilename: originalFilename,
                              capturedAt: capturedAt,
                              pixelWidth: pixelWidth,
                              pixelHeight: pixelHeight,
                              thumbnail: thumbnail,
                              sourceIdentifier: sourceIdentifier)
    }

    // MARK: - Read back

    public func item(withID id: UUID) -> VaultItem? {
        withIndexLock { index.item(withID: id) }
    }

    public func existingItem(sourceIdentifier: String) -> VaultItem? {
        withIndexLock { index.allItems.first { $0.sourceIdentifier == sourceIdentifier } }
    }

    public func readMedia(id: UUID) throws -> Data {
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { throw StoreError.mediaFileMissing }
        var output = Data()
        try streamPlaintext(of: item, at: url) { chunk in output.append(chunk) }
        return output
    }

    /// Decrypts straight to a file, for a video the player can only open from
    /// disk and for anything too big to sit in memory.
    public func exportMedia(id: UUID, to destinationURL: URL) throws {
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { throw StoreError.mediaFileMissing }

        fileManager.createFile(atPath: destinationURL.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: destinationURL) else {
            throw StoreError.cannotReadSource
        }
        defer { try? output.close() }
        try streamPlaintext(of: item, at: url) { chunk in
            try output.write(contentsOf: chunk)
        }
    }

    public func readThumbnail(id: UUID) throws -> Data? {
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        guard let name = item.thumbFilename else { return nil }
        let url = paths.thumbnailDirectory.appendingPathComponent(name, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        var output = Data()
        try streamPlaintext(of: item, at: url) { chunk in output.append(chunk) }
        return output
    }

    /// Writes a decrypted copy into the temporary directory for the video
    /// player. The caller deletes it when the player closes;
    /// `purgeTemporaryExports` clears anything left behind.
    public func temporaryExport(id: UUID, fileExtension: String = "mov") throws -> URL {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("VaultPlayback", isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        }
        let url = directory.appendingPathComponent(id.uuidString + "." + fileExtension, isDirectory: false)
        try exportMedia(id: id, to: url)
        return url
    }

    public func purgeTemporaryExports() {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("VaultPlayback", isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try? fileManager.removeItem(at: directory)
    }

    // MARK: - Change

    public func setFavorite(_ isFavorite: Bool, id: UUID) throws {
        try withIndexLock {
            guard var item = index.item(withID: id) else { throw StoreError.itemNotFound }
            item.isFavorite = isFavorite
            try index.update(item)
        }
    }

    public func moveToRecentlyDeleted(id: UUID) throws {
        try withIndexLock {
            guard var item = index.item(withID: id) else { throw StoreError.itemNotFound }
            if item.deletedAt == nil {
                item.deletedAt = now()
                try index.update(item)
            }
        }
    }

    public func restore(id: UUID) throws {
        try withIndexLock {
            guard var item = index.item(withID: id) else { throw StoreError.itemNotFound }
            guard item.deletedAt != nil else { throw StoreError.notInRecentlyDeleted }
            item.deletedAt = nil
            try index.update(item)
        }
    }

    /// Removes the record first, then the bytes. The order matters: a record
    /// that outlives its file is a photo that opens into an error, while a file
    /// that outlives its record is just bytes the next open sweeps away.
    public func purge(id: UUID) throws {
        let item: VaultItem? = withIndexLock { index.item(withID: id) }
        guard let found = item else { throw StoreError.itemNotFound }

        try withIndexLock { try index.remove(id: id) }

        let mediaURL = paths.mediaDirectory.appendingPathComponent(found.mediaFilename, isDirectory: false)
        if fileManager.fileExists(atPath: mediaURL.path) {
            try? fileManager.removeItem(at: mediaURL)
        }
        if let name = found.thumbFilename {
            let thumbURL = paths.thumbnailDirectory.appendingPathComponent(name, isDirectory: false)
            if fileManager.fileExists(atPath: thumbURL.path) {
                try? fileManager.removeItem(at: thumbURL)
            }
        }
    }

    public struct ReconcileReport: Equatable {
        public var orphanFilesRemoved: Int
        public var recordsWithoutFiles: Int

        public init(orphanFilesRemoved: Int = 0, recordsWithoutFiles: Int = 0) {
            self.orphanFilesRemoved = orphanFilesRemoved
            self.recordsWithoutFiles = recordsWithoutFiles
        }
    }

    /// Run when the vault opens. Deletes encrypted files nothing points at any
    /// more, and drops records whose file is gone: those are items that could
    /// only ever fail to open.
    @discardableResult
    public func reconcile() -> ReconcileReport {
        let items: [VaultItem] = withIndexLock { index.allItems }
        let knownMedia = Set(items.map { $0.mediaFilename })
        let knownThumbs = Set(items.compactMap { $0.thumbFilename })
        var report = ReconcileReport()

        if let files = try? fileManager.contentsOfDirectory(atPath: paths.mediaDirectory.path) {
            for name in files where !knownMedia.contains(name) {
                try? fileManager.removeItem(at: paths.mediaDirectory.appendingPathComponent(name))
                report.orphanFilesRemoved += 1
            }
        }
        if let files = try? fileManager.contentsOfDirectory(atPath: paths.thumbnailDirectory.path) {
            for name in files where !knownThumbs.contains(name) {
                try? fileManager.removeItem(at: paths.thumbnailDirectory.appendingPathComponent(name))
                report.orphanFilesRemoved += 1
            }
        }
        for item in items {
            let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
            if !fileManager.fileExists(atPath: url.path) {
                try? withIndexLock { try index.remove(id: item.id) }
                report.recordsWithoutFiles += 1
            }
        }
        return report
    }

    @discardableResult
    public func purgeExpiredDeleted() throws -> [UUID] {
        let cutoff = now().addingTimeInterval(-recentlyDeletedRetention)
        let expired: [VaultItem] = withIndexLock {
            index.allItems.filter { item in
                guard let deletedAt = item.deletedAt else { return false }
                return deletedAt <= cutoff
            }
        }
        var purged: [UUID] = []
        for item in expired {
            do {
                try purge(id: item.id)
                purged.append(item.id)
            } catch {
                // One stubborn file must not stop the rest of the sweep.
                continue
            }
        }
        return purged
    }

    // MARK: - Lists

    public func items(includeDeleted: Bool = false) -> [VaultItem] {
        let all: [VaultItem] = withIndexLock { index.allItems }
        let filtered = includeDeleted ? all : all.filter { $0.deletedAt == nil }
        return filtered.sorted { $0.capturedAt > $1.capturedAt }
    }

    public func favorites() -> [VaultItem] {
        items().filter { $0.isFavorite }
    }

    public func storageBytes() -> Int {
        let all: [VaultItem] = withIndexLock { index.allItems }
        return all.reduce(0) { $0 + $1.byteSize }
    }

    // MARK: - Internals

    private func withIndexLock<T>(_ body: () throws -> T) rethrows -> T {
        indexLock.lock()
        defer { indexLock.unlock() }
        return try body()
    }

    /// Walks the file and hands back plaintext one chunk at a time, reading a
    /// version 1 file in one piece because that is the only way it can be read.
    private func streamPlaintext(of item: VaultItem, at url: URL, body: (Data) throws -> Void) throws {
        let version = try VaultFileFormat.version(ofFileAt: url)
        if version == VaultFileFormat.chunkedVersion {
            let reader = try ChunkedFileReader(url: url, itemID: item.id, masterKey: key)
            defer { reader.close() }
            while let chunk = try reader.nextChunk() {
                try body(chunk)
            }
            return
        }
        if version == VaultFileFormat.legacyVersion {
            let envelope = try Data(contentsOf: url)
            try body(try cipher.open(envelope, using: key))
            return
        }
        throw StoreError.mediaFileMissing
    }
}
