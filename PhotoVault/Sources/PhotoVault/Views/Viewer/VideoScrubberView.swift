import UIKit
import AVFoundation

/// The transport for a film: a thin track at the bottom of the page, the
/// elapsed time on one side and the length on the other, dragged to seek.
///
/// It is a sibling of the pager's scroll view, drawn above it, not a child of a
/// page. That is what makes a drag on it impossible to page: the scroll view is
/// not its ancestor, so its pan never sees the touch at all.
///
/// AVKit is banned in this app, so this is the whole player UI: no transport
/// bar, no Done, one close control on the screen and this strip.
final class VideoScrubberView: UIView {

    private let elapsedLabel = UILabel()
    private let totalLabel = UILabel()
    private let track = UIView()
    private let played = UIView()
    private let thumb = UIView()
    /// The frame under the thumb while dragging: a still that keeps up with the
    /// finger, above the track where it cannot be covered by the hand.
    private let bubble = UIView()
    private let bubbleImage = UIImageView()
    private let bubbleTime = UILabel()
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()

    private var timeObserver: Any?
    private var isScrubbing = false
    private var duration: Double = 0
    private var preview: Double = 0
    private var hideWork: DispatchWorkItem?
    private var attached = false
    private var lastWholeSecond = -1

    private static let inset: CGFloat = 16
    private static let labelWidth: CGFloat = 46
    private static let trackHeight: CGFloat = 3
    private static let thumbSide: CGFloat = 11

    /// The pager stops its own scrolling while a drag is on the track.
    var onScrubStateChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        for label in [elapsedLabel, totalLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .center
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.6
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(label)
        }
        elapsedLabel.text = Format.clock(0)
        // Nothing until the length is known: a film that has not been measured
        // must not read 0:00.
        totalLabel.text = nil

        track.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        track.layer.cornerRadius = VideoScrubberView.trackHeight / 2
        track.layer.masksToBounds = true
        addSubview(track)

        played.backgroundColor = .white
        track.addSubview(played)

        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = VideoScrubberView.thumbSide / 2
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.35
        thumb.layer.shadowRadius = 2
        thumb.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(thumb)

        // VoiceOver: one adjustable element that says where the film is and
        // moves five percent at a time, instead of a bare track.
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = T.scrubberLabel

        pan.addTarget(self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        tap.addTarget(self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = VideoScrubberView.inset
        let labelWidth = VideoScrubberView.labelWidth
        let height = bounds.height
        elapsedLabel.frame = CGRect(x: inset, y: 0, width: labelWidth, height: height)
        totalLabel.frame = CGRect(x: bounds.width - inset - labelWidth, y: 0,
                                  width: labelWidth, height: height)

        let left = inset + labelWidth + 10
        let right = bounds.width - inset - labelWidth - 10
        let width = max(1, right - left)
        track.frame = CGRect(x: left,
                             y: (height - VideoScrubberView.trackHeight) / 2,
                             width: width,
                             height: VideoScrubberView.trackHeight)
        layoutProgress()
    }

    private func layoutProgress() {
        let width = track.bounds.width
        guard width > 0 else { return }
        let progress: CGFloat
        if duration > 0 {
            progress = CGFloat(min(max(preview / duration, 0), 1))
        } else {
            progress = 0
        }
        played.frame = CGRect(x: 0, y: 0, width: width * progress, height: track.bounds.height)
        thumb.bounds = CGRect(x: 0, y: 0,
                              width: VideoScrubberView.thumbSide,
                              height: VideoScrubberView.thumbSide)
        thumb.center = CGPoint(x: track.frame.minX + width * progress, y: track.frame.midY)
    }

    // MARK: - Attaching

    private func installBubbleIfNeeded() {
        guard bubble.superview == nil else { return }
        bubble.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        bubble.layer.cornerRadius = 10
        bubble.layer.masksToBounds = true
        bubble.isHidden = true
        bubble.isUserInteractionEnabled = false
        bubbleImage.contentMode = .scaleAspectFill
        bubbleImage.clipsToBounds = true
        bubbleImage.layer.cornerRadius = 8
        bubble.addSubview(bubbleImage)
        bubbleTime.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        bubbleTime.textColor = .white
        bubbleTime.textAlignment = .center
        bubble.addSubview(bubbleTime)
        addSubview(bubble)
    }

    private func requestPreview() {
        let seconds = preview
        SharedVideoPlayer.shared.preview(at: seconds) { [weak self] image in
            guard let self, self.isScrubbing else { return }
            self.showBubble(image: image, seconds: seconds)
        }
    }

    private func showBubble(image: UIImage?, seconds: Double) {
        installBubbleIfNeeded()
        bubbleImage.image = image
        bubbleTime.text = Format.clock(seconds)
        bubble.isHidden = false
        let size = CGSize(width: 128, height: 84)
        var x = thumb.center.x - size.width / 2
        x = min(max(x, 8), max(8, bounds.width - size.width - 8))
        let y = max(4, track.frame.minY - size.height - 14)
        bubble.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        bubbleImage.frame = CGRect(x: 4, y: 4, width: size.width - 8, height: size.height - 26)
        bubbleTime.frame = CGRect(x: 4, y: size.height - 22, width: size.width - 8, height: 18)
    }

    private func hideBubble() {
        bubble.isHidden = true
    }

    func attach() {
        guard !attached else { return }
        attached = true
        let player = SharedVideoPlayer.shared.player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4),
                                                     queue: .main) { [weak self] time in
            self?.tick(time)
        }
        tick(player.currentTime())
    }

    func detach() {
        if let timeObserver {
            SharedVideoPlayer.shared.player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        attached = false
        hideWork?.cancel()
        hideWork = nil
        isScrubbing = false
        duration = 0
        preview = 0
        lastWholeSecond = -1
        elapsedLabel.text = Format.clock(0)
        totalLabel.text = nil
        isHidden = true
        alpha = 1
        setNeedsLayout()
    }

    /// A different film: nothing about the last one carries over.
    func reset() {
        hideWork?.cancel()
        hideWork = nil
        isScrubbing = false
        duration = 0
        preview = 0
        elapsedLabel.text = Format.clock(0)
        totalLabel.text = nil
        alpha = 1
        setNeedsLayout()
    }

    /// A length read from the vault's own record of the film.
    func setDuration(_ seconds: Double?) {
        guard let seconds, seconds.isFinite, seconds > 0 else { return }
        duration = seconds
        totalLabel.text = Format.clock(seconds)
        layoutProgress()
    }

    // MARK: - Ticking

    private func updateAccessibilityValue(_ seconds: Double) {
        guard duration > 0 else { return }
        accessibilityValue = Format.clock(seconds) + " " + T.ofTotal + " " + Format.clock(duration)
    }

    private func tick(_ time: CMTime) {
        // While the finger is on the track the label belongs to the finger.
        guard !isScrubbing else { return }

        if duration <= 0, let item = SharedVideoPlayer.shared.player.currentItem {
            let length = item.duration.seconds
            if length.isFinite, length > 0 {
                duration = length
                totalLabel.text = Format.clock(length)
            }
        }

        let now = time.seconds
        if !isScrubbing { updateAccessibilityValue(now) }
        guard now.isFinite, now >= 0 else { return }
        // One tick as each whole second passes, and none on a jump.
        let whole = Int(now)
        if whole != lastWholeSecond {
            let step = whole - lastWholeSecond
            lastWholeSecond = whole
            if step == 1, SharedVideoPlayer.shared.isPlaying { Theme.Haptics.selection() }
        }

        preview = now
        elapsedLabel.text = Format.clock(now)
        layoutProgress()
    }

    // MARK: - Showing and hiding

    /// The page tap that reveals the transport is not reachable with
    /// VoiceOver, so focus is the way back to it.
    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        reveal()
    }

    func reveal() {
        hideWork?.cancel()
        hideWork = nil
        isHidden = false
        if alpha < 1 {
            UIView.animate(withDuration: 0.15) { self.alpha = 1 }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideWork?.cancel()
        hideWork = nil
        guard !isScrubbing else { return }
        // Three seconds in, the transport vanished even with VoiceOver on, and
        // the page tap that would bring it back was not reachable.
        guard !UIAccessibility.isVoiceOverRunning else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isScrubbing, SharedVideoPlayer.shared.isPlaying else { return }
            UIView.animate(withDuration: 0.3, animations: {
                self.alpha = 0
            }, completion: { _ in
                if self.alpha == 0 { self.isHidden = true }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: - Seeking

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            guard duration > 0 else { return }
            isScrubbing = true
            hideWork?.cancel()
            hideWork = nil
            alpha = 1
            isHidden = false
            onScrubStateChanged?(true)
            updateTarget(pan)
            requestPreview()
        case .changed:
            guard isScrubbing else { return }
            updateTarget(pan)
        case .ended, .cancelled, .failed:
            guard isScrubbing else { return }
            isScrubbing = false
            commitSeek()
            hideBubble()
            onScrubStateChanged?(false)
            scheduleHide()
        default:
            break
        }
    }

    @objc private func handleTap(_ tap: UITapGestureRecognizer) {
        guard duration > 0 else { return }
        let point = tap.location(in: self)
        // Only the strip itself seeks; the labels either side do not.
        guard point.x >= track.frame.minX - 8, point.x <= track.frame.maxX + 8 else { return }
        preview = duration * Double(progress(at: tap.location(in: track).x))
        elapsedLabel.text = Format.clock(preview)
        layoutProgress()
        commitSeek()
        reveal()
    }

    /// Only the strip itself takes touches. The band is 44 pt tall for a
    /// comfortable target, but the rest of it used to swallow the pager's swipe
    /// and its taps, which made a strip of the film dead.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let target = track.frame.insetBy(dx: -12, dy: -14)
        return target.contains(point)
    }

    override func accessibilityIncrement() {
        step(by: 0.05)
    }

    override func accessibilityDecrement() {
        step(by: -0.05)
    }

    private func step(by fraction: Double) {
        guard duration > 0 else { return }
        let now = SharedVideoPlayer.shared.player.currentTime().seconds
        guard now.isFinite else { return }
        preview = min(max(now + duration * fraction, 0), duration)
        elapsedLabel.text = Format.clock(preview)
        layoutProgress()
        commitSeek()
        reveal()
        accessibilityValue = Format.clock(preview) + " " + T.ofTotal + " " + Format.clock(duration)
    }

    private func progress(at x: CGFloat) -> CGFloat {
        let width = max(1, track.bounds.width)
        return min(max(x / width, 0), 1)
    }

    private func updateTarget(_ pan: UIPanGestureRecognizer) {
        preview = duration * Double(progress(at: pan.location(in: track).x))
        elapsedLabel.text = Format.clock(preview)
        layoutProgress()
        // One coarse seek per movement, and the frame that comes back is the
        // one drawn in the bubble. The zero tolerance seek is still the single
        // one on release.
        requestPreview()
    }

    private func commitSeek() {
        guard duration > 0 else { return }
        let target = CMTime(seconds: min(max(preview, 0), duration), preferredTimescale: 600)
        // Zero tolerance on release: land on the frame the label is showing.
        SharedVideoPlayer.shared.player.seek(to: target,
                                             toleranceBefore: .zero,
                                             toleranceAfter: .zero)
    }
}
