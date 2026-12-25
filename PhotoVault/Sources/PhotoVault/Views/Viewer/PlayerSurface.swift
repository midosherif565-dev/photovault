import UIKit
import AVFoundation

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
    }

    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// Attach `url` and play it from its first frame. Safe to call again for the
    /// film already attached.
    func play(url: URL) {
        VideoAudio.activate()
        // A recycle drops the layer's player; put it back before anything plays.
        if surface.player !== player { surface.player = player }
        if currentURL == url, player.currentItem != nil {
            player.play()
            return
        }
        currentURL = url

        let item: AVPlayerItem
        if let prepared = preparedItem, (prepared.asset as? AVURLAsset)?.url == url {
            item = prepared
        } else {
            item = AVPlayerItem(url: url)
        }
        preparedItem = nil

        observeStatus(of: item)
        // The layer goes empty here; the poster on the page covers it.
        player.replaceCurrentItem(with: item)
    }

    func pause() { player.pause() }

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
        player.pause()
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
                default:
                    break
                }
            }
        }
    }

    private func startFromFirstFrame(_ item: AVPlayerItem) {
        item.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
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
