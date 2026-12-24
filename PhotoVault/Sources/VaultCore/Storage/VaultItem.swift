import Foundation

public enum VaultMediaKind: String, Codable, CaseIterable {
    case photo
    case video
}

/// One encrypted asset. The bytes live in a file named by `mediaFilename`;
/// nothing in this record is secret on its own, and it never holds the bytes.
public struct VaultItem: Codable, Equatable, Identifiable {
    public var id: UUID
    public var kind: VaultMediaKind
    public var capturedAt: Date
    public var importedAt: Date
    public var originalFilename: String
    public var byteSize: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isFavorite: Bool
    public var deletedAt: Date?
    public var mediaFilename: String
    public var thumbFilename: String?
    /// The Photos library identifier this came from, when there was one, so the
    /// same photo cannot be imported twice by tapping import twice.
    public var sourceIdentifier: String?

    public init(id: UUID = UUID(),
                kind: VaultMediaKind,
                capturedAt: Date,
                importedAt: Date,
                originalFilename: String,
                byteSize: Int,
                pixelWidth: Int = 0,
                pixelHeight: Int = 0,
                isFavorite: Bool = false,
                deletedAt: Date? = nil,
                mediaFilename: String,
                thumbFilename: String? = nil,
                sourceIdentifier: String? = nil) {
        self.id = id
        self.kind = kind
        self.capturedAt = capturedAt
        self.importedAt = importedAt
        self.originalFilename = originalFilename
        self.byteSize = byteSize
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
        self.deletedAt = deletedAt
        self.mediaFilename = mediaFilename
        self.thumbFilename = thumbFilename
        self.sourceIdentifier = sourceIdentifier
    }

    public var isDeleted: Bool {
        deletedAt != nil
    }
}
