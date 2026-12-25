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
    case incompleteSource(expected: Int, written: Int)
        case itemNotFound
        case mediaFileMissing
        case notInRecentlyDeleted
        case cannotReadSource
        case verificationFailed
        /// The vault was closed. Every operation after that is refused rather
        /// than opening a fresh journal behind the one that was closed.
        case closed
    }

    public let paths: VaultPaths
    public private(set) var index: VaultIndex

    private let cipher: VaultCipher
    private let key: SymmetricKey
    private let fileManager: FileManager
    private let now: () -> Date
    private let indexLock = NSLock()

    /// How much plaintext goes into one encrypted chunk.
    public var chunkSize: Int = VaultFileFormat.defaultChunkSize

    /// The most bytes the last import or export held in memory at once. One
    /// chunk, whatever the file weighs, and a number a test can assert on
    /// without a resident-set reading that drifts on a simulator.
    public private(set) var peakChunkBytes = 0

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
                           sourceIdentifier: String? = nil,
                           duration: Double? = nil) throws -> VaultItem {
        try ensureOpen()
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
            peakChunkBytes = max(peakChunkBytes, writer.peakBytesHeld)
            // A read that ended early (a file pulled out of iCloud, a cut) used
            // to write a shorter but perfectly authenticated file, and the
            // original could then be deleted. The count is the proof.
            guard writer.plaintextBytesWritten == byteSize else {
                throw StoreError.incompleteSource(expected: byteSize,
                                                  written: writer.plaintextBytesWritten)
            }
        } catch {
            writer.cancel()
            try? fileManager.removeItem(at: mediaURL)
            throw error
        }

        var thumbFilename: String?
        if let thumbnail = thumbnail, !thumbnail.isEmpty {
            let name = identifier.uuidString + ".thumb"
            let thumbURL = paths.thumbnailURL(for: name)
            do {
                try VaultFileProtection.ensureDirectory(thumbURL.deletingLastPathComponent())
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
                             sourceIdentifier: sourceIdentifier,
                             duration: duration)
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

    /// The same path for a payload already in memory, with no plaintext copy on
    /// disk on the way. The old version wrote the whole thing to a temporary
    /// file first, which meant a second full copy of every imported photo sat
    /// unencrypted in the container until the sweep ran.
    @discardableResult
    public func importMedia(_ data: Data,
                            kind: VaultMediaKind,
                            originalFilename: String,
                            capturedAt: Date,
                            pixelWidth: Int = 0,
                            pixelHeight: Int = 0,
                            thumbnail: Data? = nil,
                            sourceIdentifier: String? = nil) throws -> VaultItem {
        try ensureOpen()
        guard !data.isEmpty else { throw StoreError.emptyMedia }

        let identifier = UUID()
        let mediaFilename = identifier.uuidString + ".bin"
        let mediaURL = paths.mediaDirectory.appendingPathComponent(mediaFilename, isDirectory: false)

        let writer = try ChunkedFileWriter(url: mediaURL, itemID: identifier, masterKey: key)
        do {
            var offset = data.startIndex
            while offset < data.endIndex {
                let end = data.index(offset, offsetBy: min(chunkSize, data.distance(from: offset, to: data.endIndex)))
                try writer.append(Data(data[offset..<end]))
                offset = end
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
            let thumbURL = paths.thumbnailURL(for: name)
            do {
                try VaultFileProtection.ensureDirectory(thumbURL.deletingLastPathComponent())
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
                             byteSize: data.count,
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

    // MARK: - Read back

    public func item(withID id: UUID) -> VaultItem? {
        withIndexLock { index.item(withID: id) }
    }

    /// Only a live item counts as "already in the vault". A photo that was
    /// deleted is still in Recently Deleted for thirty days, and treating that
    /// record as a duplicate made a re-import of the same photo look like a
    /// no-op while it stayed hidden.
    // MARK: - Recovery

    /// Rebuilds the map from the encrypted files themselves.
    ///
    /// The item id is the file name and the per-file AAD is that same id, so a
    /// file can be opened given its name. A lost or damaged journal therefore
    /// costs the capture dates and the original names, not the photos: without
    /// this the only offer was "erase the vault".
    @discardableResult
    public func recoverIndexFromMedia() throws -> Int {
        let names = (try? fileManager.contentsOfDirectory(atPath: paths.mediaDirectory.path)) ?? []
        var recovered = 0
        for name in names.sorted() where name.hasSuffix(".bin") {
            guard let id = UUID(uuidString: String(name.dropLast(4))) else { continue }
            if index.item(withID: id) != nil { continue }
            let url = paths.mediaDirectory.appendingPathComponent(name)
            guard let reader = try? ChunkedFileReader(url: url, itemID: id, masterKey: key),
                  let first = try? reader.nextChunk(),
                  !first.isEmpty else { continue }
            let kind: VaultMediaKind = MediaProbe.imageInfo(from: first) != nil ? .photo : .video
            let captured = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? now()
            let size = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
            // The thumbnail is usually still in Thumbs: without it the first
            // open threw every one of them into Orphans.
            let thumbName = "\(id.uuidString).thumb"
            let hasThumb = fileManager.fileExists(
                atPath: paths.thumbnailDirectory.appendingPathComponent(thumbName).path)
            let item = VaultItem(id: id,
                                 kind: kind,
                                 capturedAt: captured,
                                 importedAt: now(),
                                 originalFilename: "recovered-\(id.uuidString)",
                                 byteSize: size,
                                 mediaFilename: name,
                                 thumbFilename: hasThumb ? thumbName : nil)
            if (try? index.add(item)) != nil { recovered += 1 }
        }
        return recovered
    }

    public func existingItem(sourceIdentifier: String) -> VaultItem? {
        withIndexLock {
            index.allItems.first { $0.sourceIdentifier == sourceIdentifier && $0.deletedAt == nil }
        }
    }

    public func readMedia(id: UUID) throws -> Data {
        try ensureOpen()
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
        try ensureOpen()
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { throw StoreError.mediaFileMissing }

        fileManager.createFile(atPath: destinationURL.path, contents: nil)
        VaultFileProtection.apply(to: destinationURL)
        guard let output = try? FileHandle(forWritingTo: destinationURL) else {
            throw StoreError.cannotReadSource
        }
        defer { try? output.close() }
        try streamPlaintext(of: item, at: url) { chunk in
            try output.write(contentsOf: chunk)
        }
    }

    public func readThumbnail(id: UUID) throws -> Data? {
        try ensureOpen()
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        guard let name = item.thumbFilename else { return nil }
        var url = paths.thumbnailURL(for: name)
        if !fileManager.fileExists(atPath: url.path) {
            // A thumbnail written before the shards existed.
            url = paths.legacyThumbnailURL(for: name)
            guard fileManager.fileExists(atPath: url.path) else { return nil }
        }
        var output = Data()
        try streamPlaintext(of: item, at: url) { chunk in output.append(chunk) }
        return output
    }

    /// Proves the key in hand is the key this vault was written with, by
    /// unwrapping the content key of one existing file. Cheap even for a 4 GB
    /// video: it reads the header, not the file.
    public func checkKey() throws {
        let items: [VaultItem] = withIndexLock { index.allItems }
        guard let item = items.first else { return }
        let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { return }
        let version = try VaultFileFormat.version(ofFileAt: url)
        if version == VaultFileFormat.chunkedVersion {
            let reader = try ChunkedFileReader(url: url, itemID: item.id, masterKey: key)
            defer { reader.close() }
            _ = try reader.nextChunk()
            return
        }
        if version == VaultFileFormat.legacyVersion {
            let envelope = try Data(contentsOf: url)
            _ = try cipher.open(envelope, using: key)
        }
    }

    /// Reads every chunk of a stored item and checks its tag. Nothing is
    /// deleted on the strength of an import until this has come back clean:
    /// an import that wrote a truncated file used to be indistinguishable from
    /// a good one, and the original was already gone by then.
    public func verifyItem(id: UUID) throws {
        guard let item = item(withID: id) else { throw StoreError.itemNotFound }
        let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { throw StoreError.mediaFileMissing }
        var total = 0
        do {
            try streamPlaintext(of: item, at: url) { chunk in total += chunk.count }
        } catch {
            throw StoreError.verificationFailed
        }
        // Not "more than nothing": exactly the length that was recorded at
        // import. A file cut on a chunk boundary authenticates every chunk it
        // still has, so length is the only thing that catches it.
        guard total == item.byteSize else { throw StoreError.verificationFailed }
    }

    /// Writes a decrypted copy into the temporary directory for the video
    /// player. The caller deletes it when the player closes;
    /// `purgeTemporaryExports` clears anything left behind, and the app calls
    /// that on every open and every lock.
    public func temporaryExport(id: UUID, fileExtension: String = "mov") throws -> URL {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("VaultPlayback", isDirectory: true)
        try VaultFileProtection.ensureDirectory(directory)
        let url = directory.appendingPathComponent(id.uuidString + "." + fileExtension, isDirectory: false)
        // Written to a unique scratch name and then moved into place. A second
        // caller that missed the cache must never stream into the file the
        // player or the poster generator is reading.
        let scratch = directory.appendingPathComponent(id.uuidString + "-" + UUID().uuidString + "." + fileExtension,
                                                       isDirectory: false)
        do {
            try exportMedia(id: id, to: scratch)
            if fileManager.fileExists(atPath: url.path) {
                try? fileManager.removeItem(at: url)
            }
            try fileManager.moveItem(at: scratch, to: url)
        } catch {
            try? fileManager.removeItem(at: scratch)
            throw error
        }
        return url
    }

    public func purgeTemporaryExports() {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("VaultPlayback", isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try? fileManager.removeItem(at: directory)
    }

    // MARK: - Change

    /// A film imported before the length was recorded learns it once, when it
    /// is first opened, and never again: without this every legacy film would
    /// be decrypted on every scroll.
    public func setDuration(_ seconds: Double, id: UUID) throws {
        guard seconds.isFinite, seconds > 0 else { return }
        try withOpenIndex {
            guard var item = index.item(withID: id), item.duration == nil else { return }
            item.duration = seconds
            try index.update(item)
        }
    }

    public func setFavorite(_ isFavorite: Bool, id: UUID) throws {
        try withOpenIndex {
            guard var item = index.item(withID: id) else { throw StoreError.itemNotFound }
            item.isFavorite = isFavorite
            try index.update(item)
        }
    }

    public func moveToRecentlyDeleted(id: UUID) throws {
        try withOpenIndex {
            guard var item = index.item(withID: id) else { throw StoreError.itemNotFound }
            if item.deletedAt == nil {
                item.deletedAt = now()
                try index.update(item)
            }
        }
    }

    public func restore(id: UUID) throws {
        try withOpenIndex {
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
        try ensureOpen()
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
        /// Encrypted files nothing in the index points at. They are moved into
        /// Orphans/<stamp>/ and kept, never deleted.
        public var quarantinedFiles: Int
        public var recordsWithoutFiles: Int
        /// Set when the sweep refused to run because the index is empty while
        /// Media/ is not: that is a lost index, not a library of orphans.
        public var refusedBecauseIndexIsEmpty: Bool
        public var quarantineDirectory: URL?

        public init(quarantinedFiles: Int = 0,
                    recordsWithoutFiles: Int = 0,
                    refusedBecauseIndexIsEmpty: Bool = false,
                    quarantineDirectory: URL? = nil) {
            self.quarantinedFiles = quarantinedFiles
            self.recordsWithoutFiles = recordsWithoutFiles
            self.refusedBecauseIndexIsEmpty = refusedBecauseIndexIsEmpty
            self.quarantineDirectory = quarantineDirectory
        }

        public var isEmpty: Bool {
            quarantinedFiles == 0 && recordsWithoutFiles == 0 && !refusedBecauseIndexIsEmpty
        }
    }

    /// Run when the vault opens. Encrypted files nothing points at are moved
    /// aside instead of deleted, and records whose file is gone are dropped:
    /// those are items that could only ever fail to open.
    ///
    /// The destructive version of this is what turned a lost index into a lost
    /// library, so an empty index over a non-empty Media/ folder now stops the
    /// sweep instead of authorising it.
    @discardableResult
    public func reconcile() -> ReconcileReport {
        let items: [VaultItem] = withIndexLock { index.allItems }
        var report = ReconcileReport()

        let mediaFiles = (try? fileManager.contentsOfDirectory(atPath: paths.mediaDirectory.path)) ?? []
        if items.isEmpty && !mediaFiles.isEmpty {
            report.refusedBecauseIndexIsEmpty = true
            return report
        }

        let knownMedia = Set(items.map { $0.mediaFilename })
        let knownThumbs = Set(items.compactMap { $0.thumbFilename })
        let stamp = Self.stamp(for: now())
        var quarantine: URL?
        var moved = 0

        func quarantineFile(_ name: String, from directory: URL) {
            if quarantine == nil {
                let target = paths.orphanDirectory(stamp: stamp)
                try? VaultFileProtection.ensureDirectory(paths.orphansDirectory)
                try? VaultFileProtection.ensureDirectory(target)
                quarantine = target
            }
            guard let target = quarantine else { return }
            let source = directory.appendingPathComponent(name)
            let destination = target.appendingPathComponent(name)
            if (try? fileManager.moveItem(at: source, to: destination)) != nil {
                moved += 1
            }
        }

        for name in mediaFiles where !knownMedia.contains(name) {
            quarantineFile(name, from: paths.mediaDirectory)
        }
        if let thumbs = try? fileManager.contentsOfDirectory(atPath: paths.thumbnailDirectory.path) {
            for name in thumbs where !knownThumbs.contains(name) {
                quarantineFile(name, from: paths.thumbnailDirectory)
            }
        }
        report.quarantinedFiles = moved
        report.quarantineDirectory = quarantine

        for item in items {
            let url = paths.mediaDirectory.appendingPathComponent(item.mediaFilename, isDirectory: false)
            if !fileManager.fileExists(atPath: url.path) {
                try? withIndexLock { try index.remove(id: item.id) }
                report.recordsWithoutFiles += 1
            }
        }
        return report
    }

    private static func stamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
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

    private var isClosed = false

    /// Shuts the store for good: the lock is taken so a write in flight cannot
    /// be cut in half, and every later operation is refused instead of quietly
    /// reopening the journal behind the closed one.
    public func close() {
        indexLock.lock()
        isClosed = true
        index.close()
        indexLock.unlock()
    }

    /// Refuses a read once the store is closed. The thumbnail provider and the
    /// viewer kept reading a closed store, and a read that reopened the journal
    /// behind a closed handle is how a write got lost.
    /// Re-reads index.json from disk.
    ///
    /// A restore replaces the index file behind this store's back. The store's
    /// map is then stale, and a stale map is how a restore says "restored 400"
    /// and shows an empty library, and how the next compaction rewrites
    /// index.json from that map and orphans every restored file.
    public func reloadIndex() throws {
        try ensureOpen()
        try withIndexLock {
            index.close()
            index = try VaultIndex(fileURL: paths.indexFile, key: key)
        }
    }

    private func ensureOpen() throws {
        try withIndexLock {
            guard !isClosed else { throw StoreError.closed }
        }
    }

    private func withIndexLock<T>(_ body: () throws -> T) rethrows -> T {
        indexLock.lock()
        defer { indexLock.unlock() }
        return try body()
    }

    private func withOpenIndex<T>(_ body: () throws -> T) throws -> T {
        try withIndexLock {
            guard !isClosed else { throw StoreError.closed }
            return try body()
        }
    }

    /// Walks the file and hands back plaintext one chunk at a time, reading a
    /// version 1 file in one piece because that is the only way it can be read.
    private func streamPlaintext(of item: VaultItem, at url: URL, body: (Data) throws -> Void) throws {
        let version = try VaultFileFormat.version(ofFileAt: url)
        if version == VaultFileFormat.chunkedVersion {
            let reader = try ChunkedFileReader(url: url, itemID: item.id, masterKey: key)
            defer { reader.close() }
            while let chunk = try reader.nextChunk() {
                peakChunkBytes = max(peakChunkBytes, reader.peakBytesHeld)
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
