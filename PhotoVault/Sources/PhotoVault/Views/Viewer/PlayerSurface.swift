import UIKit
import AVFoundation
import CoreImage

/// The app's only video surface: one `AVPlayer`, one `AVPlayerLayer`, one view.
///
/// A single player can paint into only the most recently created layer, so the
/// viewer owns exactly one surface and moves it onto whichever page is showing
/// a film. A page never builds a layer of its own.
final class PlayerSurfaceView: UIView {

    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass guarantees the type.
        layer as! AVPlayerLayer
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        // Every touch belongs to the pager, so the film never eats a swipe.
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A layer frame animates implicitly, which leaves the film trailing the
        // page by a frame during a swipe.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

/// The one player, the one surface, and the readiness plumbing between them.
///
/// Readiness is driven by `AVPlayerLayer.isReadyForDisplay`, which is the only
/// signal that means a frame is actually on screen; `status` only means the item
/// can play. The poster under the surface covers the gap between
/// `replaceCurrentItem` and that first frame.
final class SharedVideoPlayer {

    static let shared = SharedVideoPlayer()

    let player = AVPlayer()
    let surface = PlayerSurfaceView()

    /// Main thread. The current film now has a frame on screen: fade it in.
    var onFirstFrameVisible: (() -> Void)?

    private var statusObservation: NSKeyValueObservation?
    private var readyObservation: NSKeyValueObservation?
    private var currentURL: URL?
    private var preparedItem: AVPlayerItem?
    private let guardSession = AudioSessionGuard()

    /// The film the surface is showing, so the place he stopped can be kept per
    /// film instead of per player.
    private var currentItemID: UUID?
    private var pendingResume: Double?
    /// Frames for the scrub bubble come from here, not from a second player.
    private var videoOutput: AVPlayerItemVideoOutput?
    private var endObserver: NSObjectProtocol?

    /// Main thread. The film reached its last frame.
    var onEnded: (() -> Void)?
    /// Main thread. The item could not be played at all.
    var onFailed: (() -> Void)?

    private init() {
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        // AirPlay would send the decrypted film to another screen.
        player.allowsExternalPlayback = false
        surface.player = player

        readyObservation = surface.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.onFirstFrameVisible?() }
        }

        guardSession.start()

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                            object: nil,
                                                            queue: .main) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.saveResumePosition()
            self.onEnded?()
        }
    }

    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// Attach `url` and play it from its first frame. Safe to call again for the
    /// film already attached.
    func play(url: URL, itemID: UUID? = nil) {
        VideoAudio.activate()
        // A recycle drops the layer's player; put it back before anything plays.
        if surface.player !== player { surface.player = player }
        if currentURL == url, player.currentItem != nil {
            player.play()
            return
        }
        currentURL = url
        currentItemID = itemID
        pendingResume = itemID.flatMap { VideoResumeStore.position(for: $0) }

        let item: AVPlayerItem
        if let prepared = preparedItem, (prepared.asset as? AVURLAsset)?.url == url {
            item = prepared
        } else {
            item = AVPlayerItem(url: url)
        }
        preparedItem = nil

        // The output has to be attached before the item plays, or the first
        // scrub of a film has no frames to show.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        videoOutput = output

        observeStatus(of: item)
        // The layer goes empty here; the poster on the page covers it.
        player.replaceCurrentItem(with: item)
    }

    func pause() {
        saveResumePosition()
        player.pause()
    }

    /// Ten seconds either way, clamped to the film. The badge on the page says
    /// what happened; the haptic fires with it.
    @discardableResult
    func seek(by seconds: Double) -> Double? {
        guard let item = player.currentItem else { return nil }
        let length = item.duration.seconds
        guard length.isFinite, length > 0 else { return nil }
        let now = player.currentTime().seconds
        guard now.isFinite else { return nil }
        let target = min(max(now + seconds, 0), max(length - 0.15, 0))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero)
        return target
    }

    /// A frame for the scrub bubble. The seek during the drag is coarse on
    /// purpose: the point is a picture that keeps up with the finger, and the
    /// zero-tolerance seek happens once, on release.
    func preview(at seconds: Double, completion: @escaping (UIImage?) -> Void) {
        guard let item = player.currentItem, videoOutput != nil else {
            completion(nil)
            return
        }
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let slack = CMTime(seconds: 0.4, preferredTimescale: 600)
        item.seek(to: time, toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            DispatchQueue.main.async { self?.grabFrame(at: time, attempt: 0, completion: completion) }
        }
    }

    private func grabFrame(at time: CMTime, attempt: Int, completion: @escaping (UIImage?) -> Void) {
        if let buffer = videoOutput?.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
           let image = SharedVideoPlayer.image(from: buffer) {
            completion(image)
            return
        }
        guard attempt < 6 else {
            completion(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.grabFrame(at: time, attempt: attempt + 1, completion: completion)
        }
    }

    static func image(from buffer: CVPixelBuffer) -> UIImage? {
        let ci = CIImage(cvPixelBuffer: buffer)
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func saveResumePosition() {
        guard let id = currentItemID else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 1 else { return }
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite, length > 0, seconds > length - 3 {
            VideoResumeStore.clear(for: id)
        } else {
            VideoResumeStore.save(seconds, for: id)
        }
    }

    /// Single tap: play or pause, restarting a film that has ended.
    @discardableResult
    func toggle() -> Bool {
        guard let item = player.currentItem else { return false }
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.pause()
            return false
        }
        if item.duration.isNumeric, player.currentTime() >= item.duration {
            item.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                self?.player.play()
            }
        } else {
            player.play()
        }
        return true
    }

    /// The streaming path: the asset reads its own bytes through the vault's
    /// range reader, so there is no temporary file and no full decrypt.
    func play(asset: AVAsset, itemID: UUID) {
        VideoAudio.activate()
        if surface.player !== player { surface.player = player }
        currentURL = nil
        currentItemID = itemID
        pendingResume = VideoResumeStore.position(for: itemID)
        preparedItem = nil
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        videoOutput = output
        observeStatus(of: item)
        player.replaceCurrentItem(with: item)
    }

    /// Build the next film's item without touching playback.
    @MainActor
    func prewarm(url: URL) async {
        guard currentURL != url, preparedItem == nil else { return }
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.load(.isPlayable) else { return }
            _ = try await asset.load(.duration)
            preparedItem = AVPlayerItem(asset: asset)
        } catch {
            preparedItem = nil
        }
    }

    /// Full release: the page showing the film went away, or the gallery closed.
    func recycle() {
        saveResumePosition()
        player.pause()
        videoOutput = nil
        currentItemID = nil
        pendingResume = nil
        onEnded = nil
        onFailed = nil
        statusObservation?.invalidate()
        statusObservation = nil
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        surface.player = nil
        surface.removeFromSuperview()
        onFirstFrameVisible = nil
        currentURL = nil
        preparedItem = nil
    }

    private func observeStatus(of item: AVPlayerItem) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, item === self.player.currentItem else { return }
                switch item.status {
                case .readyToPlay:
                    self.startFromFirstFrame(item)
                case .failed:
                    NSLog("PhotoVault: video item failed: %@", String(describing: item.error))
                    self.onFailed?()
                default:
                    break
                }
            }
        }
    }

    private func startFromFirstFrame(_ item: AVPlayerItem) {
        let resume = pendingResume
        pendingResume = nil
        let start = resume.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
        item.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self, item === self.player.currentItem else { return }
            // Preroll raises if the item is not ready; this is inside that guarantee.
            // It is an optimisation, and it fails on plenty of assets, so the
            // result is ignored: play either way, or a film that could not be
            // prerolled never starts and never draws a frame.
            self.player.preroll(atRate: 1.0) { _ in
                DispatchQueue.main.async {
                    guard item === self.player.currentItem else { return }
                    self.player.play()
                }
            }
        }
    }
}

/// Where each film was left. Kept per film, not per player, and dropped when a
/// film is watched to its end so the next open starts at the beginning.
enum VideoResumeStore {
    private static let prefix = "photovault.resume."

    static func position(for id: UUID) -> Double? {
        let value = UserDefaults.standard.double(forKey: prefix + id.uuidString)
        return value > 1 ? value : nil
    }

    static func save(_ seconds: Double, for id: UUID) {
        guard seconds.isFinite, seconds > 1 else { return }
        UserDefaults.standard.set(seconds, forKey: prefix + id.uuidString)
    }

    static func clear(for id: UUID) {
        UserDefaults.standard.removeObject(forKey: prefix + id.uuidString)
    }
}

/// Audio that behaves like a media app, without the Ring/Silent switch muting a
/// film the user just opened and without a way to unmute it in the app.
enum VideoAudio {

    static func activate() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            NSLog("PhotoVault: audio session failed: %@", String(describing: error))
        }
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

/// Pauses on a phone call or a pulled pair of headphones, and never resumes on
/// its own when the app comes back.
final class AudioSessionGuard {

    private var wasPlaying = false
    private var tokens: [NSObjectProtocol] = []

    func start() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        tokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                         object: session,
                                         queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.wasPlaying = SharedVideoPlayer.shared.isPlaying
                SharedVideoPlayer.shared.pause()
            case .ended:
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
                guard options.contains(.shouldResume), self.wasPlaying else { return }
                VideoAudio.activate()
                SharedVideoPlayer.shared.player.play()
            @unknown default:
                break
            }
        })

        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                         object: session,
                                         queue: .main) { note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            // Headphones unplugged: never blast the speaker.
            SharedVideoPlayer.shared.pause()
        })

        tokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                         object: nil,
                                         queue: .main) { _ in
            // A vault does not keep decoding a film behind the lock screen.
            SharedVideoPlayer.shared.pause()
        })
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}
