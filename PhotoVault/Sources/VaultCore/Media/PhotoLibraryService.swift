import Foundation
import Photos

/// Asking for the permission deletion needs.
///
/// This cannot hang off PhotoLibraryService: that is a protocol, and a static
/// member on a protocol extension cannot be called on the protocol's metatype.
/// A plain enum has one obvious type to call.
public enum PhotoLibraryAccess {
    /// Deletion needs full read-write access; "limited" cannot delete anything.
    /// Asking at the moment the option is switched on means the prompt appears
    /// while the person is looking at the switch that needs it, not in the
    /// middle of the first import.
    public static func requestDeleteAuthorization() async -> Bool {
        #if canImport(Photos)
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized { return true }
        if status == .limited || status == .denied || status == .restricted { return false }
        let asked = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return asked == .authorized
        #else
        return false
        #endif
    }
}

/// The only way the vault touches the phone's photo library: delete the
/// originals it was told to delete, and save an exported copy back out.
public protocol PhotoLibraryService: AnyObject {
    func requestReadWriteAccess() async -> Bool
    func deleteAssets(withIdentifiers identifiers: [String]) async throws
    func saveMedia(at url: URL, kind: VaultMediaKind) async throws
}

public enum PhotoLibraryError: Error, Equatable {
    case deleteFailed
    case saveFailed
    case notAuthorized
    case nothingDeleted
}

/// The decision, on its own so it can be tested without a photo library: a
/// delete that found nothing is a failure, not a success. The old code reported
/// "deleted" for an empty fetch, which let someone turn the switch on, import
/// two hundred photos, and still have every original in Photos.
public enum PhotoDeletionCheck {
    public static func failure(authorized: Bool, assetsFound: Int) -> PhotoLibraryError? {
        if !authorized { return .notAuthorized }
        if assetsFound == 0 { return .nothingDeleted }
        return nil
    }
}

/// Stands in for the real library in tests and records exactly what was asked
/// of it, so "the original was not deleted" is something a test can see.
public final class RecordingPhotoLibrary: PhotoLibraryService {
    public private(set) var deletedIdentifierBatches: [[String]] = []
    public private(set) var savedFiles: [(url: URL, kind: VaultMediaKind, data: Data)] = []
    public var authorizationGranted = true
    public var assetsFound: Int? = 1
    public var deleteError: Error?
    public var saveError: Error?

    public init() {}

    public func requestReadWriteAccess() async -> Bool {
        authorizationGranted
    }

    public func deleteAssets(withIdentifiers identifiers: [String]) async throws {
        if let error = deleteError { throw error }
        if let failure = PhotoDeletionCheck.failure(authorized: authorizationGranted,
                                                    assetsFound: assetsFound ?? identifiers.count) {
            throw failure
        }
        deletedIdentifierBatches.append(identifiers)
    }

    public func saveMedia(at url: URL, kind: VaultMediaKind) async throws {
        if let error = saveError { throw error }
        let data = (try? Data(contentsOf: url)) ?? Data()
        savedFiles.append((url: url, kind: kind, data: data))
    }
}

public final class PhotosLibraryService: PhotoLibraryService {
    public init() {}

    public func requestReadWriteAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    public func deleteAssets(withIdentifiers identifiers: [String]) async throws {
        guard !identifiers.isEmpty else { return }
        let authorized = await requestReadWriteAccess()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        if let failure = PhotoDeletionCheck.failure(authorized: authorized, assetsFound: assets.count) {
            throw failure
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? PhotoLibraryError.deleteFailed)
                }
            })
        }
    }

    public func saveMedia(at url: URL, kind: VaultMediaKind) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibraryError.notAuthorized
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                request.addResource(with: kind == .video ? .video : .photo, fileURL: url, options: options)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? PhotoLibraryError.saveFailed)
                }
            })
        }
    }
}
