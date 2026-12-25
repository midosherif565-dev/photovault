import Foundation

/// A short, content free record of what the vault did: imported, exported,
/// checked. It never holds a file name, a date or anything about a photo, so it
/// is safe to read on screen and useless to anyone who takes the phone.
public struct ActivityEntry: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable {
        case importRun, export, restore, check, rehearsal, lock
    }
    public var id: UUID
    public var kind: Kind
    public var at: Date
    public var count: Int

    public init(id: UUID = UUID(), kind: Kind, at: Date = Date(), count: Int = 0) {
        self.id = id
        self.kind = kind
        self.at = at
        self.count = count
    }
}

public final class ActivityLog {
    public static let fileName = "activity.jsonl"
    private let fileURL: URL
    private let limit = 200

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultURL(paths: VaultPaths) -> URL {
        paths.root.appendingPathComponent(fileName, isDirectory: false)
    }

    public func record(_ kind: ActivityEntry.Kind, count: Int = 0) {
        let entry = ActivityEntry(kind: kind, count: count)
        guard let line = try? JSONEncoder().encode(entry) else { return }
        var data = line
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
            VaultFileProtection.apply(to: fileURL)
        }
    }

    public func entries() -> [ActivityEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        let all = data.split(separator: 0x0A).compactMap { try? decoder.decode(ActivityEntry.self, from: Data($0)) }
        return Array(all.suffix(limit).reversed())
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
