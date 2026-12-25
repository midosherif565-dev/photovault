import Foundation
import CryptoKit

/// The import list, on disk.
///
/// A picker hands over up to 200 files, and the app used to keep that list in
/// memory: a kill in the middle lost the rest and left the person to remember
/// which photos had gone in. The queue is written before the first file is
/// touched and every finished item is removed as it lands, so a relaunch
/// resumes at the item it stopped at.
public struct ImportQueueEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var sourcePath: String
    public var kind: VaultMediaKind
    public var originalFilename: String
    public var libraryIdentifier: String?
    public var isLivePhoto: Bool
    public var addedAt: Date

    public init(id: UUID = UUID(),
                sourcePath: String,
                kind: VaultMediaKind,
                originalFilename: String,
                libraryIdentifier: String? = nil,
                isLivePhoto: Bool = false,
                addedAt: Date = Date()) {
        self.id = id
        self.sourcePath = sourcePath
        self.kind = kind
        self.originalFilename = originalFilename
        self.libraryIdentifier = libraryIdentifier
        self.isLivePhoto = isLivePhoto
        self.addedAt = addedAt
    }

    public var request: ImportRequest {
        ImportRequest(sourceURL: URL(fileURLWithPath: sourcePath),
                      kind: kind,
                      originalFilename: originalFilename,
                      capturedAt: nil,
                      libraryIdentifier: libraryIdentifier,
                      isLivePhoto: isLivePhoto)
    }
}

public final class ImportQueue {

    public enum QueueError: Error, Equatable {
        case unreadable
    }

    private let fileURL: URL
    private let mutex = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(paths: VaultPaths) -> URL {
        paths.root.appendingPathComponent("import-queue.json", isDirectory: false)
    }

    public func load() throws -> [ImportQueueEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return [] }
        do {
            return try JSONDecoder().decode([ImportQueueEntry].self, from: data)
        } catch {
            throw QueueError.unreadable
        }
    }

    public func save(_ entries: [ImportQueueEntry]) throws {
        let data = try JSONEncoder().encode(entries)
        try data.write(to: fileURL, options: .atomic)
        VaultFileProtection.apply(to: fileURL)
    }

    /// Written once, before the first file is touched, so the list survives a
    /// kill in the middle of the batch.
    @discardableResult
    public func enqueue(_ entries: [ImportQueueEntry]) throws -> [ImportQueueEntry] {
        mutex.lock()
        defer { mutex.unlock() }
        var current = (try? load()) ?? []
        let known = Set(current.map(\.id))
        current.append(contentsOf: entries.filter { !known.contains($0.id) })
        try save(current)
        return current
    }

    public var next: ImportQueueEntry? {
        (try? load())?.first
    }

    public func remaining() -> [ImportQueueEntry] {
        (try? load()) ?? []
    }

    /// Called the moment one item lands, so a crash costs at most the file in
    /// hand and never re-imports the ones already in.
    public func complete(_ id: UUID) throws {
        mutex.lock()
        defer { mutex.unlock() }
        var current = (try? load()) ?? []
        current.removeAll { $0.id == id }
        try save(current)
    }

    /// A source file that is gone cannot be imported on resume. Dropping it is
    /// the honest move: it is not waiting, it is unavailable.
    public func drop(_ id: UUID) throws {
        try complete(id)
    }

    public func clear() {
        mutex.lock()
        defer { mutex.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }

    public var count: Int { remaining().count }

    /// For tests that reopen the same file.
    public var fileURLForTests: URL { fileURL }
}

/// Proves the archive restores, instead of saying it does.
///
/// It builds a small vault in a temporary directory, exports it with a random
/// password, imports it into a second directory and compares the hash of every
/// item. Nothing touches the real vault and nothing is left behind.
public enum ArchiveRehearsal {

    public struct Result: Equatable {
        public var itemCount: Int
        public var bytes: Int
        public var archiveBytes: Int
        public var seconds: Double
        public var passed: Bool
        public var failure: String?
    }

    public static func run(iterations: UInt32 = 10_000) throws -> Result {
        let started = Date()
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("Rehearsal-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)

        let sourcePaths = VaultPaths(root: root.appendingPathComponent("source", isDirectory: true))
        try sourcePaths.prepare()
        let sourceKey = SymmetricKeyFactory.random()
        let sourceIndex = try VaultIndex(fileURL: sourcePaths.indexFile, key: sourceKey)
        let source = try VaultStore(paths: sourcePaths, index: sourceIndex, key: sourceKey)
        defer { source.close() }

        // Three small items with different shapes: a photo, a film longer than
        // one chunk, and an empty-ish file.
        var expected: [String: String] = [:]
        let samples: [(Data, VaultMediaKind, String)] = [
            (Data((0..<4_096).map { UInt8($0 % 251) }), .photo, "photo.jpg"),
            (Data((0..<(VaultFileFormat.defaultChunkSize + 777)).map { UInt8($0 % 241) }), .video, "film.mov"),
            (Data("note".utf8), .photo, "note.txt")
        ]
        for sample in samples {
            let item = try source.importMedia(sample.0, kind: sample.1, originalFilename: sample.2, capturedAt: Date())
            expected[item.id.uuidString] = VaultArchive.sha256Hex(sample.0)
        }

        let archiveURL = root.appendingPathComponent("rehearsal.pvault")
        let password = UUID().uuidString
        let written = try VaultArchive.export(store: source, password: password, to: archiveURL, iterations: iterations)
        let archiveBytes = (try? Data(contentsOf: archiveURL).count) ?? 0
        source.close()

        let targetPaths = VaultPaths(root: root.appendingPathComponent("target", isDirectory: true))
        try targetPaths.prepare()
        let targetKey = SymmetricKeyFactory.random()
        let restored = try VaultArchive.importArchive(at: archiveURL,
                                                      password: password,
                                                      into: targetPaths,
                                                      masterKey: targetKey)
        let targetIndex = try VaultIndex(fileURL: targetPaths.indexFile, key: targetKey)
        let target = try VaultStore(paths: targetPaths, index: targetIndex, key: targetKey)
        defer { target.close() }

        var passed = restored == written
        var failure: String?
        for item in target.items() {
            let hash = VaultArchive.sha256Hex(try target.readMedia(id: item.id))
            if expected[item.id.uuidString] != hash {
                passed = false
                failure = item.originalFilename
                break
            }
        }
        return Result(itemCount: restored,
                      bytes: expected.count,
                      archiveBytes: archiveBytes,
                      seconds: Date().timeIntervalSince(started),
                      passed: passed,
                      failure: failure)
    }
}

/// One place that makes a random 256 bit key, so the rehearsal and the app
/// cannot drift apart.
public enum SymmetricKeyFactory {
    public static func random() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }
}
