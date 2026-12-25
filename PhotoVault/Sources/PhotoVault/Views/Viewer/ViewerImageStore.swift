import UIKit
import VaultCore

/// The viewer's pictures, decoded at the size they are drawn and kept in a
/// cache bounded by bytes.
///
/// The page on screen used to ask for a fixed 2400 px and the page beside it for
/// 1600 px. A 3x phone is about 1290 x 2796 px, so the page on screen was a
/// picture smaller than the glass, stretched past its own pixels, and the
/// neighbour was about 57 percent of the screen height: soft, then sharp after
/// the swipe landed. The size is now worked out per asset from the view's bounds
/// and the screen scale, capped at the asset's own pixels so nothing is ever
/// enlarged.
final class ViewerImageStore {

    static let shared = ViewerImageStore()

    /// Reads the decrypted bytes for an item. Set by the viewer when it opens.
    /// Called on a background queue only.
    var provider: ((UUID) -> Data?)?

    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "com.mohamed.photovault.viewer.decode",
                                      qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let mutex = NSLock()
    private var waiters: [String: [(UIImage?) -> Void]] = [:]
    private var memoryToken: NSObjectProtocol?

    private init() {
        // About ten 3x screens of decoded pixels, two more than the five slots
        // can ever need at once.
        cache.countLimit = 8
        cache.totalCostLimit = 128 * 1024 * 1024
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

    // MARK: - Sizes

    /// The screen's pixel size for a view: its bounds times the display scale.
    static func pixelBox(for view: UIView) -> CGSize {
        let scale: CGFloat
        if let screen = view.window?.screen {
            scale = screen.scale
        } else if view.traitCollection.displayScale > 0 {
            scale = view.traitCollection.displayScale
        } else {
            scale = 3
        }
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGSize(width: (bounds.width * scale).rounded(),
                      height: (bounds.height * scale).rounded())
    }

    /// The largest size this asset is shown at inside `box`, aspect fit, never
    /// larger than the asset itself.
    static func fitted(pixelWidth: Int, pixelHeight: Int, in box: CGSize) -> CGSize {
        let width = CGFloat(max(pixelWidth, 0))
        let height = CGFloat(max(pixelHeight, 0))
        guard width > 0, height > 0, box.width > 0, box.height > 0 else { return box }
        let scale = min(box.width / width, box.height / height, 1)
        return CGSize(width: max(1, (width * scale).rounded(.up)),
                      height: max(1, (height * scale).rounded(.up)))
    }

    /// The long edge to decode at, in pixels.
    static func maxPixel(for item: VaultItem, in box: CGSize) -> Int {
        let size = fitted(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight, in: box)
        return max(1, Int(max(size.width, size.height).rounded()))
    }

    private func key(_ id: UUID, _ box: CGSize) -> String {
        "\(id.uuidString)@\(Int(box.width))x\(Int(box.height))"
    }

    // MARK: - Loading

    /// A synchronous hit, so a page can be painted in the same frame as a swipe.
    func cachedImage(for item: VaultItem, box: CGSize) -> UIImage? {
        cache.object(forKey: key(item.id, box) as NSString)
    }

    /// Main thread in, main thread out. The completion runs synchronously when
    /// the picture is already decoded.
    func load(item: VaultItem, box: CGSize, completion: @escaping (UIImage?) -> Void) {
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
        let id = item.id
        queue.async { [weak self] in
            guard let self else { return }
            var picture: UIImage?
            if let data = self.provider?(id),
               let scaled = MediaProbe.downsampledImage(data, maxPixelSize: maxPixel) {
                picture = UIImage(cgImage: scaled)
            }
            if let picture {
                self.cache.setObject(picture,
                                     forKey: k as NSString,
                                     cost: ViewerImageStore.cost(picture))
            }
            self.mutex.lock()
            let callbacks = self.waiters.removeValue(forKey: k) ?? []
            self.mutex.unlock()
            DispatchQueue.main.async {
                for callback in callbacks { callback(picture) }
            }
        }
    }

    /// The page left the window: its waiters are dropped. A decode already
    /// running still fills the cache, so swiping back is instant.
    func cancel(item: VaultItem, box: CGSize) {
        mutex.lock()
        waiters.removeValue(forKey: key(item.id, box))
        mutex.unlock()
    }

    /// Viewer closed, memory warning, or the app left the screen.
    func clear() {
        cache.removeAllObjects()
        mutex.lock()
        waiters.removeAll()
        mutex.unlock()
    }

    private static func cost(_ image: UIImage) -> Int {
        if let cg = image.cgImage { return cg.bytesPerRow * cg.height }
        return Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    }
}
