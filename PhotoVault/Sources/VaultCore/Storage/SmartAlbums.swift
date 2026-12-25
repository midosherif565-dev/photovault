import Foundation
import CryptoKit

/// A search the owner decided to keep. It stores the words and the two
/// switches, never the results: a smart album is a saved question, so it stays
/// correct as the library grows.
public struct SmartAlbum: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var query: String
    public var onlyFavorites: Bool
    public var onlyVideos: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(),
                name: String,
                query: String,
                onlyFavorites: Bool = false,
                onlyVideos: Bool = false,
                createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.query = query
        self.onlyFavorites = onlyFavorites
        self.onlyVideos = onlyVideos
        self.createdAt = createdAt
    }

    public var tokens: [String] {
        query.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    public func matches(_ item: VaultItem) -> Bool {
        if item.isDeleted { return false }
        if onlyFavorites && !item.isFavorite { return false }
        if onlyVideos && item.kind != .video { return false }
        let words = tokens
        guard !words.isEmpty else { return true }
        let haystack = (item.originalFilename + " " + item.kind.rawValue).lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    public func apply(to items: [VaultItem]) -> [VaultItem] {
        items.filter(matches).sorted { $0.capturedAt > $1.capturedAt }
    }
}

/// Saved searches live beside the index, sealed with the same master key. The
/// album names are the owner's words about his own photos, so they are not left
/// readable on disk.
public final class SmartAlbumStore {
    public enum AlbumError: Error, Equatable {
        case unreadable
        case sealed
    }

    private let fileURL: URL
    private let key: SymmetricKey
    private let cipher = VaultCipher()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(fileURL: URL, key: SymmetricKey) {
        self.fileURL = fileURL
        self.key = key
    }

    public func load() throws -> [SmartAlbum] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return [] }
        do {
            let plain = try cipher.open(data, using: key, authenticating: Data("smart-albums-v1".utf8))
            return try decoder.decode([SmartAlbum].self, from: plain)
        } catch {
            throw AlbumError.unreadable
        }
    }

    public func save(_ albums: [SmartAlbum]) throws {
        let plain = try encoder.encode(albums)
        let sealed = try cipher.seal(plain, using: key, authenticating: Data("smart-albums-v1".utf8))
        try sealed.write(to: fileURL, options: .atomic)
        VaultFileProtection.apply(to: fileURL)
    }

    @discardableResult
    public func add(_ album: SmartAlbum) throws -> [SmartAlbum] {
        var albums = try load()
        if let index = albums.firstIndex(where: { $0.id == album.id }) {
            albums[index] = album
        } else {
            albums.append(album)
        }
        try save(albums)
        return albums
    }

    @discardableResult
    public func remove(id: UUID) throws -> [SmartAlbum] {
        var albums = try load()
        albums.removeAll { $0.id == id }
        try save(albums)
        return albums
    }
}

/// Two files are the same photo when the decrypted originals hash the same.
/// This only ever reports; nothing is deleted without a second, explicit yes.
public struct DuplicateGroup: Equatable {
    public var sha256: String
    public var items: [VaultItem]
    public var wastedBytes: Int

    public init(sha256: String, items: [VaultItem]) {
        self.sha256 = sha256
        self.items = items
        self.wastedBytes = items.dropFirst().reduce(0) { $0 + $1.byteSize }
    }
}

public enum DuplicateScanner {

    /// Hashes the decrypted original of every live item. Sizes are compared
    /// first, because two photos of different lengths cannot be the same file
    /// and hashing a film to learn that is wasted work.
    public static func groups(in store: VaultStore,
                              progress: ((Int, Int) -> Void)? = nil) throws -> [DuplicateGroup] {
        let items = store.items(includeDeleted: false)
        var bySize: [Int: [VaultItem]] = [:]
        for item in items {
            bySize[item.byteSize, default: []].append(item)
        }
        var buckets: [String: [VaultItem]] = [:]
        let candidates = bySize.values.filter { $0.count > 1 }.flatMap { $0 }
        for (index, item) in candidates.enumerated() {
            let plain = try store.readMedia(id: item.id)
            let digest = SHA256.hash(data: plain).map { String(format: "%02x", $0) }.joined()
            buckets[digest, default: []].append(item)
            progress?(index + 1, candidates.count)
        }
        return buckets
            .filter { $0.value.count > 1 }
            .map { DuplicateGroup(sha256: $0.key, items: $0.value.sorted { $0.importedAt < $1.importedAt }) }
            .sorted { $0.wastedBytes > $1.wastedBytes }
    }
}
