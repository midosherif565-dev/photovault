import Foundation
import AVFoundation
import VaultCore

/// How long a film is, read once per film and kept.
///
/// The vault does not store a duration with the item, so the film's own file is
/// the only place to ask, and the answer never changes for that file. The read
/// runs off the main thread and the caller hides the text until it lands, so a
/// cell never shows 0:00 for a film it has not measured.
final class VideoDurationStore {

    static let shared = VideoDurationStore()

    /// Decrypts a film to a scratch file and returns it. Set by the app; called
    /// on a background queue only.
    var urlProvider: ((VaultItem) -> URL?)
    /// Called the first time a film's length is measured, so the vault can
    /// keep it and no screen ever decrypts that film for its length again.
    /// Set and read under `mutex`: the setter is on the main thread and the
    /// reader is on this store's queue.
    private var learnedHook: ((UUID, Double) -> Void)?

    func setLearnedHook(_ hook: ((UUID, Double) -> Void)?) {
        mutex.lock()
        learnedHook = hook
        mutex.unlock()
    }

    private let cache = NSCache<NSString, NSNumber>()
    private let queue = DispatchQueue(label: "com.mohamed.photovault.durations",
                                      qos: .utility,
                                      autoreleaseFrequency: .workItem)
    private let mutex = NSLock()
    private var waiters: [UUID: [(Double?) -> Void]] = [:]

    private init() {
        cache.countLimit = 400
    }

    func cached(_ id: UUID) -> Double? {
        cache.object(forKey: id.uuidString as NSString)?.doubleValue
    }

    /// Main thread in, main thread out. At most one read per film at a time.
    func duration(for item: VaultItem, completion: @escaping (Double?) -> Void) {
        let id = item.id
        if let known = cached(id) {
            completion(known)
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

        queue.async { [weak self] in
            guard let self else { return }
            self.mutex.lock()
            let learned = self.learnedHook
            self.mutex.unlock()
            // The decrypt is the expensive part and it stays on this serial
            // queue; the asset read is asynchronous.
            let url = self.urlProvider?(item)
            Task {
                var seconds: Double?
                if let url {
                    let asset = AVURLAsset(url: url)
                    if let time = try? await asset.load(.duration) {
                        let value = time.seconds
                        if value.isFinite, value > 0 { seconds = value }
                    }
                }
                if let seconds {
                    self.cache.setObject(NSNumber(value: seconds), forKey: id.uuidString as NSString)
                    learned?(id, seconds)
                }
                self.mutex.lock()
                let callbacks = self.waiters.removeValue(forKey: id) ?? []
                self.mutex.unlock()
                DispatchQueue.main.async {
                    for callback in callbacks { callback(seconds) }
                }
            }
        }
    }

    /// A purged film's answer is no longer true of anything.
    func forget(_ id: UUID) {
        cache.removeObject(forKey: id.uuidString as NSString)
        mutex.lock()
        waiters[id] = nil
        mutex.unlock()
    }

    func clear() {
        cache.removeAllObjects()
        mutex.lock()
        waiters.removeAll()
        mutex.unlock()
    }
}
