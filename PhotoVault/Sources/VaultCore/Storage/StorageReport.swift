import Foundation

/// What the vault actually costs, read from the files on disk rather than
/// estimated: the plaintext the photos add up to, the encrypted bytes they
/// occupy, and the difference, which is the price of the format.
public struct StorageReport: Equatable {

    public struct KindBucket: Equatable {
        public var kind: VaultMediaKind
        public var count: Int
        public var plaintextBytes: Int64
    }

    public struct MonthBucket: Equatable {
        public var month: Date
        public var count: Int
        public var plaintextBytes: Int64
    }

    public var itemCount: Int
    public var plaintextBytes: Int64
    public var encryptedMediaBytes: Int64
    public var thumbnailBytes: Int64
    public var indexBytes: Int64
    public var byKind: [KindBucket]
    public var byMonth: [MonthBucket]
    public var largest: [VaultItem]

    /// The bytes the format itself adds: a nonce prefix and a wrapped key per
    /// file, and a 16 byte tag on every 1 MiB chunk.
    public var overheadBytes: Int64 {
        max(0, encryptedMediaBytes - plaintextBytes)
    }

    public var totalOnDiskBytes: Int64 {
        encryptedMediaBytes + thumbnailBytes + indexBytes
    }
}

public enum StorageBreakdown {

    public static func report(store: VaultStore, calendar: Calendar = .current) throws -> StorageReport {
        let items = store.items(includeDeleted: false)
        let plaintext = items.reduce(Int64(0)) { $0 + Int64($1.byteSize) }

        var kinds: [VaultMediaKind: StorageReport.KindBucket] = [:]
        for item in items {
            var bucket = kinds[item.kind] ?? StorageReport.KindBucket(kind: item.kind, count: 0, plaintextBytes: 0)
            bucket.count += 1
            bucket.plaintextBytes += Int64(item.byteSize)
            kinds[item.kind] = bucket
        }

        var months: [Date: StorageReport.MonthBucket] = [:]
        for item in items {
            let components = calendar.dateComponents([.year, .month], from: item.capturedAt)
            guard let month = calendar.date(from: components) else { continue }
            var bucket = months[month] ?? StorageReport.MonthBucket(month: month, count: 0, plaintextBytes: 0)
            bucket.count += 1
            bucket.plaintextBytes += Int64(item.byteSize)
            months[month] = bucket
        }

        return StorageReport(itemCount: items.count,
                             plaintextBytes: plaintext,
                             encryptedMediaBytes: directoryBytes(store.paths.mediaDirectory),
                             thumbnailBytes: directoryBytes(store.paths.thumbnailDirectory),
                             indexBytes: fileBytes(store.paths.indexFile) ?? 0,
                             byKind: kinds.values.sorted { $0.plaintextBytes > $1.plaintextBytes },
                             byMonth: months.values.sorted { $0.month > $1.month },
                             largest: items.sorted { $0.byteSize > $1.byteSize }.prefix(10).map { $0 })
    }

    public static func directoryBytes(_ url: URL) -> Int64 {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: url,
                                                             includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                             options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for entry in entries {
            if let size = fileBytes(entry) {
                total += size
            } else if let nested = try? manager.contentsOfDirectory(at: entry,
                                                                   includingPropertiesForKeys: [.fileSizeKey],
                                                                   options: [.skipsHiddenFiles]) {
                for file in nested { total += fileBytes(file) ?? 0 }
            }
        }
        return total
    }

    public static func fileBytes(_ url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let type = attributes?[.type] as? FileAttributeType, type == .typeRegular else { return nil }
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
