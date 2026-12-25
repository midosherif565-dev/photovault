import Foundation

/// The check that turns "the import died at 38 GB" into "it refused at the
/// start and said why". A vault write needs room for the encrypted copy while
/// the original is still on the phone, plus the space iOS keeps for itself.
public enum ImportSpaceError: Error, Equatable {
    case insufficientSpace(needed: Int64, available: Int64)
}

public enum ImportSpace {
    /// The encrypted file plus its temporary ciphertext during the verified
    /// import, with a margin.
    public static let headroom: Double = 1.15
    /// iOS needs room of its own to keep working; below this an import is
    /// refused even if the arithmetic says it fits.
    public static let reserveBytes: Int64 = 500 * 1024 * 1024

    public static func requiredBytes(forSourceBytes bytes: Int64) -> Int64 {
        guard bytes > 0 else { return reserveBytes }
        return Int64((Double(bytes) * headroom).rounded(.up)) + reserveBytes
    }

    /// `volumeAvailableCapacityForImportantUsage` is the number Apple wants
    /// apps to use: it includes space iOS will purge for a request it judges
    /// important. The file system's free size is the fallback, and it is
    /// always the smaller of the two.
    public static func availableImportantBytes(at url: URL) -> Int64? {
        #if canImport(Darwin)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
           let free = attributes[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }

    /// Throws when the copy would not fit. An unreadable volume does not block
    /// the import: refusing on a number the phone would not give is worse than
    /// trying, because the per-file write still fails loudly.
    public static func check(bytes: Int64, at url: URL) throws {
        guard let available = availableImportantBytes(at: url) else { return }
        let needed = requiredBytes(forSourceBytes: bytes)
        guard available >= needed else {
            throw ImportSpaceError.insufficientSpace(needed: needed, available: available)
        }
    }

    public static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
