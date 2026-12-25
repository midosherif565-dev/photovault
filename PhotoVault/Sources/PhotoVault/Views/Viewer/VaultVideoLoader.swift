import Foundation
import AVFoundation
import UniformTypeIdentifiers
import VaultCore

/// Plays a film straight out of the vault.
///
/// AVFoundation will not open a file it cannot read, so it is handed a URL with
/// a scheme nobody else serves. Every byte range it asks for arrives here, is
/// decrypted from the chunked vault file on demand, and is handed back. The
/// whole film is never written to a temporary file and never held in memory.
final class VaultVideoLoader: NSObject, AVAssetResourceLoaderDelegate {

    static let scheme = "vaultmedia"

    private let reader: VaultRangeReader
    private let queue = DispatchQueue(label: "com.mohamed.photovault.videoloader", qos: .userInitiated)

    init(reader: VaultRangeReader) {
        self.reader = reader
    }

    static func makeURL(for id: UUID, fileExtension: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = id.uuidString
        components.path = "/film." + (fileExtension.isEmpty ? "mov" : fileExtension)
        return components.url
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        queue.async { [weak self] in
            guard let self else { return }
            if let information = request.contentInformationRequest {
                information.contentType = UTType.movie.identifier
                information.contentLength = self.reader.plaintextLength
                information.isByteRangeAccessSupported = true
            }
            guard let dataRequest = request.dataRequest else {
                request.finishLoading()
                return
            }
            let offset = dataRequest.currentOffset != 0 ? dataRequest.currentOffset : dataRequest.requestedOffset
            let wanted = dataRequest.requestedLength
            let remaining = max(0, self.reader.plaintextLength - offset)
            let length = Int(min(Int64(wanted), remaining))
            guard length > 0 else {
                request.finishLoading()
                return
            }
            do {
                let bytes = try self.reader.read(offset: offset, length: length)
                dataRequest.respond(with: bytes)
                request.finishLoading()
            } catch {
                request.finishLoading(with: error)
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        loadingRequest.finishLoading()
    }
}

/// Keeps the loader alive for as long as the asset is in use: an AVURLAsset
/// holds its resource loader delegate weakly, and a released loader means a
/// film that stops dead in the middle.
final class VaultPlaybackRegistry {
    static let shared = VaultPlaybackRegistry()
    private var loaders: [UUID: VaultVideoLoader] = [:]
    private var assets: [UUID: AVURLAsset] = [:]
    /// Touched from the main thread when a page settles and from the background
    /// when one recycles, so the dictionaries are guarded, not isolated.
    private let lock = NSLock()

    func asset(for item: VaultItem, reader: VaultRangeReader) -> AVURLAsset? {
        lock.lock()
        let existing = assets[item.id]
        lock.unlock()
        if let existing { return existing }
        let fileExtension = (item.originalFilename as NSString).pathExtension.lowercased()
        guard let url = VaultVideoLoader.makeURL(for: item.id, fileExtension: fileExtension) else { return nil }
        let asset = AVURLAsset(url: url)
        let loader = VaultVideoLoader(reader: reader)
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "com.mohamed.photovault.videoloader.delegate"))
        lock.lock()
        loaders[item.id] = loader
        assets[item.id] = asset
        lock.unlock()
        return asset
    }

    func release(_ id: UUID) {
        lock.lock()
        assets[id] = nil
        loaders[id] = nil
        lock.unlock()
    }

    func releaseAll() {
        lock.lock()
        assets.removeAll()
        loaders.removeAll()
        lock.unlock()
    }
}
