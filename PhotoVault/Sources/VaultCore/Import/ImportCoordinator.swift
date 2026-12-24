import Foundation

/// One thing to import, named by the file it is in. The file is read once, a
/// chunk at a time, and never loaded into memory.
public struct ImportRequest {
    public var sourceURL: URL
    public var kind: VaultMediaKind
    public var originalFilename: String
    /// nil means "work it out from the file": the EXIF date for a photo, the
    /// asset's creation date for a video.
    public var capturedAt: Date?
    public var libraryIdentifier: String?
    /// A Live Photo is a photo plus its own video half. Deleting the original
    /// would take the moving part with it, so the switch is ignored for these.
    public var isLivePhoto: Bool

    public init(sourceURL: URL,
                kind: VaultMediaKind,
                originalFilename: String,
                capturedAt: Date? = nil,
                libraryIdentifier: String? = nil,
                isLivePhoto: Bool = false) {
        self.sourceURL = sourceURL
        self.kind = kind
        self.originalFilename = originalFilename
        self.capturedAt = capturedAt
        self.libraryIdentifier = libraryIdentifier
        self.isLivePhoto = isLivePhoto
    }
}

public struct ImportOutcome {
    public enum DeletionState: Equatable {
        case notRequested
        case deleted
        case failed
        case skippedLivePhoto
    }

    public var item: VaultItem
    public var deletion: DeletionState
    public var isDuplicate: Bool

    public init(item: VaultItem, deletion: DeletionState, isDuplicate: Bool = false) {
        self.item = item
        self.deletion = deletion
        self.isDuplicate = isDuplicate
    }
}

public enum ImportError: Error, Equatable {
    case notAnImage
    case emptySource
}

/// Import one asset: encrypt it into the vault first, and only then, if the
/// switch is on, delete the original from the photo library. The order is the
/// whole point: a failed import leaves the library untouched.
public final class ImportCoordinator {
    private let store: VaultStore
    private let settings: VaultSettings
    private let library: PhotoLibraryService

    public init(store: VaultStore, settings: VaultSettings, library: PhotoLibraryService) {
        self.store = store
        self.settings = settings
        self.library = library
    }

    @discardableResult
    public func importOne(_ request: ImportRequest) async throws -> ImportOutcome {
        // The same photo, tapped twice, is one item. Without this the library
        // fills with copies and every byte is encrypted again.
        if let identifier = request.libraryIdentifier, !identifier.isEmpty,
           let existing = store.existingItem(sourceIdentifier: identifier) {
            return ImportOutcome(item: existing, deletion: .notRequested, isDuplicate: true)
        }

        var capturedAt = request.capturedAt ?? Date()
        var width = 0
        var height = 0
        var thumbnail: Data?

        switch request.kind {
        case .photo:
            guard let info = MediaProbe.imageInfo(fromURL: request.sourceURL) else {
                throw ImportError.notAnImage
            }
            width = info.width
            height = info.height
            thumbnail = MediaProbe.thumbnailJPEG(fromURL: request.sourceURL)
            if request.capturedAt == nil {
                capturedAt = MediaProbe.creationDate(fromURL: request.sourceURL) ?? Date()
            }
        case .video:
            let info = MediaProbe.videoInfo(from: request.sourceURL)
            width = info.pixelWidth
            height = info.pixelHeight
            thumbnail = info.poster
            if request.capturedAt == nil {
                capturedAt = info.creationDate ?? Date()
            }
        }

        let item = try store.importFile(at: request.sourceURL,
                                        kind: request.kind,
                                        originalFilename: request.originalFilename,
                                        capturedAt: capturedAt,
                                        pixelWidth: width,
                                        pixelHeight: height,
                                        thumbnail: thumbnail,
                                        sourceIdentifier: request.libraryIdentifier)

        guard settings.deleteOriginalsAfterImport,
              let identifier = request.libraryIdentifier,
              !identifier.isEmpty else {
            return ImportOutcome(item: item, deletion: .notRequested)
        }

        if request.isLivePhoto {
            return ImportOutcome(item: item, deletion: .skippedLivePhoto)
        }

        do {
            try await library.deleteAssets(withIdentifiers: [identifier])
            return ImportOutcome(item: item, deletion: .deleted)
        } catch {
            return ImportOutcome(item: item, deletion: .failed)
        }
    }

    /// Decrypts to a temporary file and hands that file to Photos, so exporting
    /// a video does not pull it into memory either.
    public func exportToLibrary(id: UUID) async throws {
        guard let item = store.item(withID: id) else {
            throw VaultStore.StoreError.itemNotFound
        }
        let temporaryURL = try store.temporaryExport(id: id,
                                                     fileExtension: item.kind == .video ? "mov" : "jpg")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try await library.saveMedia(at: temporaryURL, kind: item.kind)
    }
}
