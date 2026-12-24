import Foundation

/// The list of what is in the vault, kept as a journal: one line per change,
/// appended, never rewritten. A lookup is a dictionary hit.
///
/// The old version rewrote the whole array on every change, so importing n
/// items cost n² bytes of writing: 40,000 items came to roughly 290 GB of disk
/// traffic. Now an add costs one line, and every 512 changes the journal is
/// folded back into one line per item so it cannot grow without bound.
///
/// The file starts with a version line, a copy is kept as `.bak` before every
/// compaction, and a main file that cannot be read falls back to that copy
/// instead of leaving the app with an empty vault.
public final class VaultIndex {

    public enum IndexError: Error, Equatable {
        case corruptLine(Int)
        case unsupportedVersion(Int)
        case unreadable
    }

    public static let formatVersion = 1
    public static let compactionThreshold = 512

    private struct Entry: Codable {
        enum Operation: String, Codable {
            case header
            case add
            case update
            case remove
        }

        var op: Operation
        var item: VaultItem?
        var id: UUID?
        var v: Int?

        init(op: Operation, item: VaultItem? = nil, id: UUID? = nil, v: Int? = nil) {
            self.op = op
            self.item = item
            self.id = id
            self.v = v
        }
    }

    private var byID: [UUID: VaultItem] = [:]
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var appendHandle: FileHandle?
    private var appendsSinceCompaction = 0

    /// How many bytes this index has written since it was opened, so a test can
    /// hold the write cost of an import to a budget instead of guessing.
    public private(set) var totalBytesWritten = 0
    public private(set) var compactionCount = 0
    public private(set) var recoveredFromBackup = false

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601

        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try loadFile(at: fileURL)
        } catch {
            let backup = backupURL
            guard FileManager.default.fileExists(atPath: backup.path) else { throw error }
            byID.removeAll()
            do {
                try loadFile(at: backup)
            } catch {
                throw IndexError.unreadable
            }
            recoveredFromBackup = true
            try compact()
        }
    }

    deinit {
        try? appendHandle?.close()
    }

    public var count: Int { byID.count }

    public var allItems: [VaultItem] { Array(byID.values) }

    public func item(withID id: UUID) -> VaultItem? { byID[id] }

    public func add(_ item: VaultItem) throws {
        byID[item.id] = item
        try append(Entry(op: .add, item: item))
    }

    public func update(_ item: VaultItem) throws {
        byID[item.id] = item
        try append(Entry(op: .update, item: item))
    }

    public func remove(id: UUID) throws {
        byID.removeValue(forKey: id)
        try append(Entry(op: .remove, id: id))
    }

    /// Folds the journal into one line per item. Called on its own every 512
    /// changes, after a recovery, and before a backup.
    public func compact() throws {
        try? appendHandle?.close()
        appendHandle = nil

        if FileManager.default.fileExists(atPath: fileURL.path) {
            let backup = backupURL
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }

        let temporaryURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".compacting")
        try? FileManager.default.removeItem(at: temporaryURL)
        FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temporaryURL)

        var payload = Data()
        payload.append(try encoder.encode(Entry(op: .header, v: VaultIndex.formatVersion)))
        payload.append(0x0A)
        for item in byID.values {
            payload.append(try encoder.encode(Entry(op: .add, item: item)))
            payload.append(0x0A)
        }
        try handle.write(contentsOf: payload)
        try handle.synchronize()
        try handle.close()
        totalBytesWritten += payload.count

        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporaryURL)
            } else {
                try FileManager.default.moveItem(at: temporaryURL, to: fileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.moveItem(at: temporaryURL, to: fileURL)
        }

        appendsSinceCompaction = 0
        compactionCount += 1
    }

    // MARK: - Internals

    private var backupURL: URL {
        fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".bak")
    }

    private func loadFile(at url: URL) throws {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return }

        let trimmed = data.drop { byte in
            byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
        }
        if trimmed.first == UInt8(ascii: "[") {
            // The format before the journal: one JSON array of every item.
            let items = try decoder.decode([VaultItem].self, from: data)
            for item in items { byID[item.id] = item }
            try compact()
            return
        }

        var lineNumber = 0
        var sawHeader = false
        for line in data.split(separator: 0x0A) {
            lineNumber += 1
            if line.isEmpty { continue }
            let entry: Entry
            do {
                entry = try decoder.decode(Entry.self, from: Data(line))
            } catch {
                throw IndexError.corruptLine(lineNumber)
            }
            if entry.op == .header {
                let version = entry.v ?? VaultIndex.formatVersion
                if version > VaultIndex.formatVersion {
                    throw IndexError.unsupportedVersion(version)
                }
                sawHeader = true
                continue
            }
            if !sawHeader {
                throw IndexError.corruptLine(lineNumber)
            }
            apply(entry)
        }
    }

    private func append(_ entry: Entry) throws {
        var payload = try encoder.encode(entry)
        payload.append(0x0A)
        let handle = try writableHandle()
        try handle.write(contentsOf: payload)
        totalBytesWritten += payload.count
        appendsSinceCompaction += 1
        if appendsSinceCompaction >= VaultIndex.compactionThreshold {
            try compact()
        }
    }

    private func writableHandle() throws -> FileHandle {
        if let handle = appendHandle { return handle }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            let header = try encoder.encode(Entry(op: .header, v: VaultIndex.formatVersion))
            let handle = try FileHandle(forWritingTo: fileURL)
            var payload = header
            payload.append(0x0A)
            try handle.write(contentsOf: payload)
            totalBytesWritten += payload.count
            appendHandle = handle
            return handle
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        appendHandle = handle
        return handle
    }

    private func apply(_ entry: Entry) {
        switch entry.op {
        case .add, .update:
            if let item = entry.item { byID[item.id] = item }
        case .remove:
            if let id = entry.id { byID.removeValue(forKey: id) }
        case .header:
            break
        }
    }
}
