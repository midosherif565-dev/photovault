import Foundation
import CryptoKit

/// The list of what is in the vault, kept as a journal: one line per change,
/// appended, never rewritten. A lookup is a dictionary hit.
///
/// The old version rewrote the whole array on every change, so importing n
/// items cost n² bytes of writing: 40,000 items came to roughly 290 GB of disk
/// traffic. Now an add costs one line, and every 512 changes the journal is
/// folded back into one line per item so it cannot grow without bound.
///
/// Three rules keep a damaged file from turning into a lost library:
///
///  * A line that will not decode is only tolerated as the very last line of
///    the file, where a half written append leaves a torn tail. Anywhere else
///    the file is treated as damaged and the copy taken before the last fold is
///    tried instead. Everything that did decode is kept either way.
///  * The live file is never deleted. Folding writes a new file and swaps it in
///    with `replaceItemAt`, and the pre-fold copy is only refreshed from a file
///    that loaded cleanly, so recovery can never overwrite the one good copy
///    with the damaged one.
///  * With a key, every line is encrypted except the operation and the item id.
///    A file-level read of the container then shows that something was added,
///    updated or removed, and nothing about what the photo is.
public final class VaultIndex {

    public enum IndexError: Error, Equatable {
        case corruptLine(Int)
        case unsupportedVersion(Int)
        case unreadable
        case readOnly
        case closed
    }

    public static let formatVersion = 2
    public static let compactionThreshold = 512

    private struct Entry: Codable {
        /// Kept as a string so an operation written by a newer build is a no-op
        /// here instead of making every line in the file undecodable.
        var op: String
        var id: UUID?
        var v: Int?
        /// Plaintext item, for a journal written before the lines were sealed.
        var item: VaultItem?
        /// Sealed item, for a journal written with a key.
        var data: Data?

        static let header = "header"
        static let add = "add"
        static let update = "update"
        static let remove = "remove"
    }

    private var byID: [UUID: VaultItem] = [:]
    private let fileURL: URL
    private let key: SymmetricKey?
    private let cipher: VaultCipher
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var appendHandle: FileHandle?
    /// Set by close(): no append may reopen the handle afterwards.
    private var isClosed = false
    private var appendsSinceCompaction = 0
    /// False once the live file is known to be damaged, so folding never
    /// overwrites the copy taken before the last clean fold.
    private var primaryIsTrustworthy = true

    public private(set) var totalBytesWritten = 0
    public private(set) var compactionCount = 0
    public private(set) var recoveredFromBackup = false
    /// Lines that could not be decoded and were skipped, so the app can say a
    /// change was lost instead of silently showing a shorter library.
    public private(set) var droppedLines = 0
    /// A journal written by a newer build opens read-only: it is readable, and
    /// nothing here may write to it and destroy what that build stored.
    public private(set) var isReadOnly = false

    public init(fileURL: URL, key: SymmetricKey? = nil, cipher: VaultCipher = VaultCipher()) throws {
        self.fileURL = fileURL
        self.key = key
        self.cipher = cipher
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601

        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        var primaryError: Error?
        if size > 0 {
            do {
                try loadFile(at: fileURL)
                return
            } catch {
                if case IndexError.unsupportedVersion = error {
                    // Readable but not writable. Do not fall back to a copy:
                    // the newer build's file is the real one.
                    isReadOnly = true
                    return
                }
                primaryError = error
            }
        }

        // The live file is empty or damaged. The copy taken before the last fold
        // is the only other place the library exists, so it is tried before the
        // caller is told the index is gone.
        byID.removeAll()
        droppedLines = 0
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            if let primaryError = primaryError { throw primaryError }
            return
        }
        do {
            try loadFile(at: backupURL)
        } catch {
            throw primaryError ?? IndexError.unreadable
        }
        recoveredFromBackup = true
        primaryIsTrustworthy = false
        preserveDamagedPrimary()
        try compact()
    }


    public var count: Int { byID.count }

    public var allItems: [VaultItem] { Array(byID.values) }

    public func item(withID id: UUID) -> VaultItem? { byID[id] }

    // The journal is written first and memory follows. Mutating memory first
    // left a record for an item that was never journalled when the append
    // failed (a locked device, a full disk), so the grid showed a photo whose
    // file did not exist and a re-import treated it as already saved.
    public func add(_ item: VaultItem) throws {
        guard !isReadOnly else { throw IndexError.readOnly }
        try append(Entry(op: Entry.add, id: item.id, item: item))
        byID[item.id] = item
        try? compactIfNeeded()
    }

    public func update(_ item: VaultItem) throws {
        guard !isReadOnly else { throw IndexError.readOnly }
        try append(Entry(op: Entry.update, id: item.id, item: item))
        byID[item.id] = item
        try? compactIfNeeded()
    }

    public func remove(id: UUID) throws {
        guard !isReadOnly else { throw IndexError.readOnly }
        try append(Entry(op: Entry.remove, id: id))
        byID.removeValue(forKey: id)
        try? compactIfNeeded()
    }

    /// Releases the append handle. Two indexes on one file is how a stale
    /// offset ends up written over newer lines: the vault has to close this
    /// before another one can be opened on the same journal.
    public func close() {
        try? appendHandle?.close()
        appendHandle = nil
        isClosed = true
    }

    deinit {
        try? appendHandle?.close()
    }

    /// Folds the journal into one line per item. Called on its own every 512
    /// changes, after a recovery, and before a backup.
    public func compact() throws {
        guard !isClosed else { throw IndexError.closed }
        guard !isReadOnly else { throw IndexError.readOnly }
        try? appendHandle?.close()
        appendHandle = nil

        var payload = Data()
        payload.append(try encoder.encode(Entry(op: Entry.header, v: VaultIndex.formatVersion)))
        payload.append(0x0A)
        for item in byID.values {
            payload.append(try encodeEntry(Entry(op: Entry.add, id: item.id, item: item)))
            payload.append(0x0A)
        }

        if FileManager.default.fileExists(atPath: fileURL.path) {
            // Only a file that loaded cleanly is allowed to replace the copy
            // taken before the last fold. Otherwise a damaged live file would
            // be copied over the one good copy, which is how a recoverable
            // index became an unrecoverable one.
            if primaryIsTrustworthy {
                let backup = backupURL
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
        }
        // Written to a sibling file and renamed into place: the live index is
        // never deleted first, so a failure here leaves the previous one whole.
        try payload.write(to: fileURL, options: .atomic)
        VaultFileProtection.apply(to: fileURL)
        totalBytesWritten += payload.count
        primaryIsTrustworthy = true

        appendsSinceCompaction = 0
        compactionCount += 1
    }

    // MARK: - Internals

    private var backupURL: URL {
        fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".bak")
    }

    private var damagedURL: URL {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        return fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".corrupt-" + stamp)
    }

    /// Keeps the damaged file instead of overwriting it, so nothing about what
    /// happened is thrown away before someone can look at it.
    private func preserveDamagedPrimary() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { return }
        try? FileManager.default.moveItem(at: fileURL, to: damagedURL)
    }

    private func encodeEntry(_ entry: Entry) throws -> Data {
        var outbound = entry
        if let key = key, let item = entry.item {
            let body = try encoder.encode(item)
            let aad = Data((entry.op + "|" + (entry.id?.uuidString ?? "")).utf8)
            outbound.data = try cipher.seal(body, using: key, authenticating: aad)
            outbound.item = nil
        }
        return try encoder.encode(outbound)
    }

    private func decodeEntry(_ data: Data) throws -> Entry {
        let entry = try decoder.decode(Entry.self, from: data)
        guard let sealedBody = entry.data else { return entry }
        guard let key = key else { throw IndexError.unreadable }
        let aad = Data((entry.op + "|" + (entry.id?.uuidString ?? "")).utf8)
        let body = try cipher.open(sealedBody, using: key, authenticating: aad)
        var decoded = entry
        decoded.item = try decoder.decode(VaultItem.self, from: body)
        return decoded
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

        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        var lineNumber = 0
        var sawHeader = false
        for line in lines {
            lineNumber += 1
            if line.isEmpty { continue }
            let entry: Entry
            do {
                entry = try decodeEntry(Data(line))
            } catch {
                let isLastContentLine = !lines[lineNumber...].contains { !$0.isEmpty }
                if isLastContentLine {
                    // A torn tail: the append was cut off. Everything before it
                    // is still good, so it is kept and the loss is counted.
                    droppedLines += 1
                    break
                }
                throw IndexError.corruptLine(lineNumber)
            }
            if entry.op == Entry.header {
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
        if !sawHeader {
            // Nothing decoded at all, and not even a header: this is a damaged
            // file, not an empty vault.
            throw IndexError.corruptLine(1)
        }
    }

    private func append(_ entry: Entry) throws {
        // The handle was reopened after close, which is how a write landed on a
        // journal another index had already taken over.
        guard !isClosed else { throw IndexError.closed }
        var payload = try encodeEntry(entry)
        payload.append(0x0A)
        let handle = try writableHandle()
        try handle.write(contentsOf: payload)
        // The line has to be on the disk before anything is allowed to delete
        // the original photo on the strength of it.
        try handle.synchronize()
        totalBytesWritten += payload.count
        appendsSinceCompaction += 1
    }

    /// Compaction folds what is in memory into the file, so it may only run
    /// after the caller's change is in memory too. Doing it inside append, as
    /// it used to, wrote the journal one item short at every threshold.
    private func compactIfNeeded() throws {
        guard appendsSinceCompaction >= VaultIndex.compactionThreshold else { return }
        try compact()
    }

    private func writableHandle() throws -> FileHandle {
        if let handle = appendHandle { return handle }
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        // A zero-byte file is a first append that died before its header. Treat
        // it as missing: appending to it wrote an add line with no header, and
        // the vault could never be read again.
        if size == 0 {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            VaultFileProtection.apply(to: fileURL)
            let header = try encodeEntry(Entry(op: Entry.header, v: VaultIndex.formatVersion))
            let handle = try FileHandle(forWritingTo: fileURL)
            var payload = header
            payload.append(0x0A)
            try handle.write(contentsOf: payload)
            try handle.synchronize()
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
        case Entry.add, Entry.update:
            if let item = entry.item { byID[item.id] = item }
        case Entry.remove:
            if let id = entry.id { byID.removeValue(forKey: id) }
        default:
            // An operation this build does not know about is skipped, never an
            // error: a newer build writing one must not cost the whole journal.
            break
        }
    }
}
