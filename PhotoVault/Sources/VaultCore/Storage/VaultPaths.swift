import Foundation

public enum VaultPathError: Error, Equatable {
    case applicationSupportUnavailable
}

/// Every file the vault owns, under one directory inside the app sandbox, kept
/// out of iCloud backup so the encrypted library really does stay on the phone.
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

    public var indexFile: URL {
        root.appendingPathComponent("index.json", isDirectory: false)
    }

    public func prepare() throws {
        let manager = FileManager.default
        for directory in [root, mediaDirectory, thumbnailDirectory] {
            if !manager.fileExists(atPath: directory.path) {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            }
        }
        excludeFromBackup()
    }

    /// Best effort by design: a device that refuses the flag still gets a
    /// working vault, and the app never claims the files are backed up.
    private func excludeFromBackup() {
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
