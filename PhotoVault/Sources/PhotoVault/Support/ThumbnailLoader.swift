import Foundation
import UIKit
import VaultCore

/// Decrypts thumbnails off the main thread, at the size they are drawn, and
/// keeps a bounded number of them in memory.
///
/// Three things this fixes: the cache had no limit, the queue was serial so a
/// screenful of tiles decoded one at a time, and a second request for a tile
/// that was already loading was answered with nothing, which left the cell
/// blank until it scrolled away and back.
final class ThumbnailLoader {
    static let maxPixelSize = 320
    private static let memoryLimit = 64 * 1024 * 1024
    private static let itemLimit = 400

    private let cache = NSCache<NSString, UIImage>()
    private let queue: OperationQueue
    /// Prefetch runs behind the cells that are on screen: the same cache and
    /// the same in-flight map, a lower queue.
    private let prefetchQueue: OperationQueue
    private var waiters: [UUID: [(UIImage?) -> Void]] = [:]
    private let mutex = NSLock()
    /// The ids the grid wants right now. A prefetch operation checks this
    /// before it decrypts anything, so a fast scroll does not leave thousands
    /// of decodes running behind it, and a lock leaves none running at all.
    private var wanted: Set<UUID> = []
    private let wantedLock = NSLock()

    var provider: ((UUID) -> Data?)?

    init() {
        cache.totalCostLimit = ThumbnailLoader.memoryLimit
        cache.countLimit = ThumbnailLoader.itemLimit
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        queue.name = "com.mohamed.photovault.thumbnails"
        self.queue = queue
        let prefetch = OperationQueue()
        prefetch.maxConcurrentOperationCount = 2
        prefetch.qualityOfService = .utility
        prefetch.name = "com.mohamed.photovault.thumbnails.prefetch"
        self.prefetchQueue = prefetch
    }

    /// The window the grid is about to show. Requests share the single-flight
    /// map, so a cell that arrives while its prefetch is running waits on the
    /// same decode instead of starting a second one.
    func prefetch(_ ids: [UUID]) {
        wantedLock.lock()
        wanted = Set(ids)
        wantedLock.unlock()
        // Whatever was queued for the window the finger has already left is
        // no longer wanted; the queue was never cancelled before.
        prefetchQueue.cancelAllOperations()
        let missing = ids.filter { cached($0) == nil }
        guard !missing.isEmpty else { return }
        for id in missing {
            prefetchQueue.addOperation { [weak self] in
                guard let self, self.isWanted(id) else { return }
                self.load(id) { _ in }
            }
        }
    }

    private func isWanted(_ id: UUID) -> Bool {
        wantedLock.lock()
        defer { wantedLock.unlock() }
        return wanted.contains(id)
    }

    /// Drops every queued prefetch. Called when the window changes (through
    /// prefetch itself) and when the vault locks, so nothing keeps decrypting
    /// behind the lock screen.
    func cancelPrefetch() {
        wantedLock.lock()
        wanted.removeAll()
        wantedLock.unlock()
        prefetchQueue.cancelAllOperations()
    }

    func cached(_ id: UUID) -> UIImage? {
        cache.object(forKey: id.uuidString as NSString)
    }

    func load(_ id: UUID, completion: @escaping (UIImage?) -> Void) {
        if let hit = cached(id) {
            completion(hit)
            return
        }

        mutex.lock()
        if var pending = waiters[id] {
            pending.append(completion)
            waiters[id] = pending
            mutex.unlock()
            return
        }
        waiters[id] = [completion]
        mutex.unlock()

        queue.addOperation { [weak self] in
            guard let self = self else { return }
            let data = self.provider?(id)
            var image: UIImage?
            if let data = data,
               let decoded = MediaProbe.downsampledImage(data, maxPixelSize: ThumbnailLoader.maxPixelSize) {
                image = UIImage(cgImage: decoded)
            }
            if let image = image {
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                // A decode still running when clear() emptied the waiters
                // (the vault closed) must not refill the cache from behind
                // the lock screen.
                self.mutex.lock()
                if self.waiters[id] != nil {
                    self.cache.setObject(image, forKey: id.uuidString as NSString, cost: cost)
                }
                self.mutex.unlock()
            }
            self.mutex.lock()
            let callbacks = self.waiters.removeValue(forKey: id) ?? []
            self.mutex.unlock()
            DispatchQueue.main.async {
                for callback in callbacks { callback(image) }
            }
        }
    }

    func clear() {
        mutex.lock()
        waiters.removeAll()
        mutex.unlock()
        // Queued decodes for a vault that just closed are wasted work and,
        // worse, they would refill the cache with pictures from behind the
        // lock screen. Cancel what has not started yet.
        queue.cancelAllOperations()
        cache.removeAllObjects()
    }
}
