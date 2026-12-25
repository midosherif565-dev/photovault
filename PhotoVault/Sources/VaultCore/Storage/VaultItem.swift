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
    /// How long a film runs, read once at import. Optional and decoded with
    /// decodeIfPresent, so an index written before this field existed still
    /// opens: those films simply learn their length the first time one is
    /// watched.
    public var duration: Double?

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
                sourceIdentifier: String? = nil,
                duration: Double? = nil) {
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
        self.duration = duration
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, capturedAt, importedAt, originalFilename, byteSize
        case pixelWidth, pixelHeight, isFavorite, deletedAt, mediaFilename
        case thumbFilename, sourceIdentifier, duration
    }

    /// Hand-written so a missing `duration` is nil rather than a failed decode.
    /// Everything else decodes exactly as the synthesised version did.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        kind = try box.decode(VaultMediaKind.self, forKey: .kind)
        capturedAt = try box.decode(Date.self, forKey: .capturedAt)
        importedAt = try box.decode(Date.self, forKey: .importedAt)
        originalFilename = try box.decode(String.self, forKey: .originalFilename)
        byteSize = try box.decode(Int.self, forKey: .byteSize)
        pixelWidth = try box.decode(Int.self, forKey: .pixelWidth)
        pixelHeight = try box.decode(Int.self, forKey: .pixelHeight)
        isFavorite = try box.decode(Bool.self, forKey: .isFavorite)
        deletedAt = try box.decodeIfPresent(Date.self, forKey: .deletedAt)
        mediaFilename = try box.decode(String.self, forKey: .mediaFilename)
        thumbFilename = try box.decodeIfPresent(String.self, forKey: .thumbFilename)
        sourceIdentifier = try box.decodeIfPresent(String.self, forKey: .sourceIdentifier)
        duration = try box.decodeIfPresent(Double.self, forKey: .duration)
    }

    public var isDeleted: Bool {
        deletedAt != nil
    }
}
