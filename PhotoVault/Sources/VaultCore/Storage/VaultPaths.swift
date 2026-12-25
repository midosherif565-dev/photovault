import Foundation

public enum VaultPathError: Error, Equatable {
    case applicationSupportUnavailable
}

/// Every file the vault owns, under one directory inside the app sandbox, kept
/// out of iCloud backup so the encrypted library really does stay on the phone.
///
/// The exclusion is written and then read back. A phone that refuses the flag
/// used to look identical to one that accepted it, and the app went on saying
/// the library was on the phone while iCloud was copying the encrypted files -
/// with no key, so a restore would produce a vault nothing can open. The result
/// is kept in `backupExclusionHolds` so the app can say which of the two
/// happened instead of guessing.
public struct VaultPaths {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func applicationDefault() throws -> VaultPaths {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw VaultPathError.applicationSupportUnavailable
        }
        return VaultPaths(root: base.appendingPathComponent("Vault", isDirectory: true))
    }

    public var mediaDirectory: URL {
        root.appendingPathComponent("Media", isDirectory: true)
    }

    public var thumbnailDirectory: URL {
        root.appendingPathComponent("Thumbs", isDirectory: true)
    }

    /// Thumbnails are sharded two characters deep: a library of 30,000 items in
    /// one flat folder makes every directory read and every backup slower, and
    /// the shard is derivable from the file name so nothing has to be looked up.
    public func thumbnailURL(for name: String) -> URL {
        let shard = String(name.prefix(2))
        return thumbnailDirectory
            .appendingPathComponent(shard, isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    /// Where a thumbnail written before the shards existed still lives. Read
    /// after the sharded path misses, so an old vault opens without a migration
    /// pass over tens of thousands of files.
    public func legacyThumbnailURL(for name: String) -> URL {
        thumbnailDirectory.appendingPathComponent(name, isDirectory: false)
    }

    /// A copy of the wrapped master key beside the photos. The Keychain can be
    /// emptied while the app container survives (a reinstall, a restore to a new
    /// phone, a re-sign with a different team), and then every file is intact
    /// and no key exists anywhere. The envelope is already sealed under a key
    /// derived from the passcode, so a copy on disk adds no exposure.
    public var envelopeFile: URL {
        root.appendingPathComponent("key-envelope.json")
    }

    public var indexFile: URL {
        root.appendingPathComponent("index.json", isDirectory: false)
    }

    /// Where encrypted files that nothing in the index points at are moved to.
    /// Nothing here is ever deleted by the app: a lost index used to turn the
    /// whole library into "orphans" and delete it.
    public var orphansDirectory: URL {
        root.appendingPathComponent("Orphans", isDirectory: true)
    }

    public func orphanDirectory(stamp: String) -> URL {
        orphansDirectory.appendingPathComponent(stamp, isDirectory: true)
    }

    public func prepare() throws {
        for directory in [root, mediaDirectory, thumbnailDirectory] {
            try VaultFileProtection.ensureDirectory(directory)
        }
        applyBackupExclusion()
    }

    /// True when every path the vault owns is marked as excluded from backup.
    /// Reading it back is the only way to know the phone accepted the flag.
    public var backupExclusionHolds: Bool {
        var paths = [root, mediaDirectory, thumbnailDirectory, indexFile]
        if FileManager.default.fileExists(atPath: orphansDirectory.path) {
            paths.append(orphansDirectory)
        }
        for path in paths {
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            if !Self.isExcluded(path) { return false }
        }
        return true
    }

    // MARK: - Backup exclusion

    /// Best effort, then verified: a device that refuses the flag still gets a
    /// working vault, and the app is told so it can warn instead of claiming
    /// the library never leaves the phone.
    private func applyBackupExclusion() {
        for path in [root, mediaDirectory, thumbnailDirectory, orphansDirectory, indexFile] {
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            Self.setExcluded(path, true)
        }
    }

    static func isExcluded(_ url: URL) -> Bool {
        #if canImport(Darwin)
        let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup ?? false
        #else
        return true
        #endif
    }

    static func setExcluded(_ url: URL, _ excluded: Bool) {
        #if canImport(Darwin)
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? mutable.setResourceValues(values)
        #else
        _ = url
        _ = excluded
        #endif
    }
}
