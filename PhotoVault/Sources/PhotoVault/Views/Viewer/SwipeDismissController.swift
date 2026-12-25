import UIKit

/// Swipe down to leave the viewer.
///
/// One pan on the viewer's root view drives a transform and an alpha. It starts
/// only on a pull that is clearly vertical and downward, it declines while the
/// page is zoomed, and it recognises alongside the pager's pan and then takes
/// the pager out of the gesture. It deliberately has no failure requirement
/// against the pager's pan: a scroll view's pan keeps recognising even when
/// there is nothing to scroll, so that direction can leave the drag blocked.
final class SwipeDismissController: NSObject, UIGestureRecognizerDelegate {

    private enum Tune {
        static let referenceFraction: CGFloat = 0.45
        static let finishProgress: CGFloat = 0.35
        static let finishVelocity: CGFloat = 900
        static let minimumScale: CGFloat = 0.55
        static let verticalDominance: CGFloat = 1.6
        static let cancelDuration: TimeInterval = 0.32
        static let fadeTo: CGFloat = 0.35
    }

    private weak var host: UIView?
    private let pan = UIPanGestureRecognizer()
    private var progress: CGFloat = 0

    /// True while the current page is zoomed in: a vertical drag pans the photo.
    var isZoomedIn: () -> Bool = { false }
    /// The pager's pan, so this one can recognise alongside it.
    var pagerPan: () -> UIPanGestureRecognizer? = { nil }
    /// The drag started or ended. The pager stops competing while it runs.
    var onDragStateChanged: ((Bool) -> Void)?
    /// 0 at rest, 1 at the reference distance. Drives the chrome's fade.
    var onProgress: ((CGFloat) -> Void)?
    var onDismiss: () -> Void = {}

    init(host: UIView) {
        self.host = host
        super.init()
        pan.addTarget(self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        host.addGestureRecognizer(pan)
    }

    // MARK: - Gesture delegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan, let host else { return true }
        guard !isZoomedIn() else { return false }
        let velocity = pan.velocity(in: host)
        guard velocity.y > 0 else { return false }
        return abs(velocity.y) > abs(velocity.x) * Tune.verticalDominance
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan, let pagerPan = pagerPan() else { return false }
        return other === pagerPan
    }

    // MARK: - Driving

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let host else { return }
        let translation = pan.translation(in: host)

        switch pan.state {
        case .began:
            onDragStateChanged?(true)

        case .changed:
            let downward = max(0, translation.y)
            let reference = max(1, host.bounds.height * Tune.referenceFraction)
            progress = min(1, downward / reference)

            let scale = 1 - (1 - Tune.minimumScale) * progress
            host.transform = CGAffineTransform(translationX: 0, y: downward)
                .scaledBy(x: scale, y: scale)
            host.alpha = 1 - (1 - Tune.fadeTo) * progress
            onProgress?(progress)

        case .ended, .cancelled, .failed:
            let velocity = pan.velocity(in: host).y
            let shouldFinish = progress >= Tune.finishProgress || velocity >= Tune.finishVelocity
            if shouldFinish {
                finish(velocity: velocity)
            } else {
                cancel()
            }

        default:
            break
        }
    }

    private func finish(velocity: CGFloat) {
        guard let host else {
            onProgress?(0)
            onDragStateChanged?(false)
            onDismiss()
            return
        }
        let remaining = max(0, host.bounds.height - host.transform.ty)
        let duration = min(0.28, max(0.12, TimeInterval(remaining / max(abs(velocity), 900))))
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseIn], animations: {
            host.transform = host.transform.translatedBy(x: 0, y: remaining)
            host.alpha = 0
        }, completion: { _ in
            self.progress = 0
            self.onProgress?(0)
            self.onDragStateChanged?(false)
            // Dismiss first, then put the host back: resetting before the cover
            // leaves one frame of the full-size viewer on screen.
            self.onDismiss()
            // A viewer presented again comes back whole, not shrunk.
            host.transform = .identity
            host.alpha = 1
        })
    }

    private func cancel() {
        guard let host else {
            onProgress?(0)
            onDragStateChanged?(false)
            return
        }
        UIView.animate(withDuration: Tune.cancelDuration, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.curveEaseOut], animations: {
            host.transform = .identity
            host.alpha = 1
        }, completion: { _ in
            self.progress = 0
            self.onProgress?(0)
            self.onDragStateChanged?(false)
        })
    }
}
