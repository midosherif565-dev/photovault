import Foundation

/// File protection, in one place.
///
/// Every file the vault writes is created with `createFile(contents: nil)`,
/// which gives the file the default class
/// `CompleteUntilFirstUserAuthentication`: readable while the phone is locked
/// after the first unlock, which is not what an encrypted vault wants. These
/// helpers put `.complete` on a file or a folder and are no-ops on platforms
/// without the protection classes, so the same code compiles for the tests.
public enum VaultFileProtection {
    public static func apply(to url: URL) {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                               ofItemAtPath: url.path)
        #endif
    }

    public static func applyToDirectory(_ url: URL) {
        apply(to: url)
    }

    /// Creates a directory that carries `.complete`, including when it already
    /// exists, so an old folder made before this change is fixed on the next
    /// open instead of staying at the weaker class.
    public static func ensureDirectory(_ url: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        }
        applyToDirectory(url)
    }
}
