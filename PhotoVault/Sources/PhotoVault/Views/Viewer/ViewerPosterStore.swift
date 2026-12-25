import UIKit
import AVFoundation
import VaultCore

/// Full-screen posters for video pages: the film's own first frame, generated at
/// the size it is drawn and off the main thread.
///
/// The vault keeps a 500 px poster next to each film for the grid. Upscaled to a
/// full screen it is soft, so the page uses it only for the instant before the
/// real poster lands. Generating without `maximumSize` would hand back a 4K
/// frame of about 33 MB per video.
final class ViewerPosterStore {

    static let shared = ViewerPosterStore()

    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "com.mohamed.photovault.viewer.posters",
                                      qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let mutex = NSLock()
    private var waiters: [String: [(UIImage?) -> Void]] = [:]
    private var memoryToken: NSObjectProtocol?

    private init() {
        cache.countLimit = 4
        cache.totalCostLimit = 48 * 1024 * 1024
        memoryToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main) { [weak self] _ in
                self?.clear()
            }
    }

    deinit {
        if let memoryToken { NotificationCenter.default.removeObserver(memoryToken) }
    }

    private func key(_ id: UUID, _ box: CGSize) -> String {
        "\(id.uuidString)@\(Int(box.width))x\(Int(box.height))"
    }

    func cachedPoster(for item: VaultItem, box: CGSize) -> UIImage? {
        cache.object(forKey: key(item.id, box) as NSString)
    }

    /// Main thread in, main thread out. `url` decrypts the film to a scratch
    /// file and is called on a background queue.
    func poster(item: VaultItem,
                box: CGSize,
                url: @escaping () -> URL?,
                completion: @escaping (UIImage?) -> Void) {
        let k = key(item.id, box)
        if let hit = cache.object(forKey: k as NSString) {
            completion(hit)
            return
        }

        mutex.lock()
        if var pending = waiters[k] {
            pending.append(completion)
            waiters[k] = pending
            mutex.unlock()
            return
        }
        waiters[k] = [completion]
        mutex.unlock()

        let maxPixel = ViewerImageStore.maxPixel(for: item, in: box)
        queue.async { [weak self] in
            guard let self else { return }
            var picture: UIImage?
            if let file = url() {
                picture = ViewerPosterStore.generate(url: file, maxPixel: maxPixel)
            }
            if let picture {
                self.cache.setObject(picture,
                                     forKey: k as NSString,
                                     cost: ViewerPosterStore.cost(picture))
            }
            self.mutex.lock()
            let callbacks = self.waiters.removeValue(forKey: k) ?? []
            self.mutex.unlock()
            DispatchQueue.main.async {
                for callback in callbacks { callback(picture) }
            }
        }
    }

    func cancel(item: VaultItem, box: CGSize) {
        mutex.lock()
        waiters.removeValue(forKey: key(item.id, box))
        mutex.unlock()
    }

    func clear() {
        cache.removeAllObjects()
        mutex.lock()
        waiters.removeAll()
        mutex.unlock()
    }

    private static func generate(url: URL, maxPixel: Int) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        // Respect rotation metadata, or a portrait film's poster is sideways.
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        guard let frame = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return UIImage(cgImage: frame)
    }

    private static func cost(_ image: UIImage) -> Int {
        if let cg = image.cgImage { return cg.bytesPerRow * cg.height }
        return Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    }
}
