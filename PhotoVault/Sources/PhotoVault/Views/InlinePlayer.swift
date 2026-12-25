import SwiftUI
import UIKit
import AVKit
import AVFoundation

/// The film, in Apple's player, filling the page.
///
/// The viewer's chrome stays the only chrome: the player is not presented, so it
/// keeps no close of its own, and the one close button the photos have is the
/// one a video has. The film starts by itself when the page becomes the page on
/// screen and stops the moment it is not.
///
/// The player's view owns every touch over it, so the page's swipes live here as
/// recognizers: left and right turn the page, down closes the viewer. The
/// player's own controls keep their touches, so a drag on the scrubber scrubs.
struct InlinePlayer: UIViewControllerRepresentable {
    let url: URL
    /// False while the page is off screen or the app is in the background.
    let playing: Bool
    let onStep: (Bool) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(playing: playing, onStep: onStep, onDismiss: onDismiss)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        // Without this the silent switch mutes a video the user asked for.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let player = AVPlayer(url: url)
        // AirPlay would send the decrypted film to another screen. The vault
        // keeps it on this phone.
        player.allowsExternalPlayback = false

        let controller = VaultPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = false
        controller.updatesNowPlayingInfoCenter = false
        context.coordinator.attach(to: controller)
        // A video starts by itself: the page is the film, and a tap before it
        // plays is a step the viewer does not need.
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.sync(playing: playing, player: controller.player)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        controller.player?.pause()
        controller.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var playing: Bool
        private let onStep: (Bool) -> Void
        private let onDismiss: () -> Void

        init(playing: Bool, onStep: @escaping (Bool) -> Void, onDismiss: @escaping () -> Void) {
            self.playing = playing
            self.onStep = onStep
            self.onDismiss = onDismiss
        }

        func attach(to controller: AVPlayerViewController) {
            let directions: [UISwipeGestureRecognizer.Direction] = [.left, .right, .down]
            for direction in directions {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
                swipe.direction = direction
                swipe.delegate = self
                // The player still gets its taps and its scrubber.
                swipe.cancelsTouchesInView = false
                controller.view.addGestureRecognizer(swipe)
            }
        }

        /// Only when the state actually changes. The user can pause from the
        /// player's own bar, and a redraw must not start the film again.
        func sync(playing: Bool, player: AVPlayer?) {
            guard let player, playing != self.playing else { return }
            self.playing = playing
            if playing {
                player.play()
            } else {
                player.pause()
            }
        }

        @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
            switch gesture.direction {
            case .left:
                onStep(true)
            case .right:
                onStep(false)
            case .down:
                onDismiss()
            default:
                break
            }
        }

        /// A touch that starts on the player's own controls belongs to them: a
        /// drag on the scrubber scrubs, it does not turn the page.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view: UIView? = touch.view
            while let current = view {
                if current is UIControl { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// Apple's player with its own close taken out.
///
/// AVKit adds a Done button whenever the player sits inside a presented screen,
/// and this one does: the viewer is a cover. That button dismisses the whole
/// viewer, and the viewer's chrome already has the one close button, so the
/// player's is hidden rather than shown beside it. The check is by the action
/// the button runs, not by its title, so it does not depend on the language.
final class VaultPlayerViewController: AVPlayerViewController {
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        hideDoneButton(in: view)
    }

    private func hideDoneButton(in root: UIView) {
        for subview in root.subviews {
            if let control = subview as? UIControl, !control.isHidden {
                for target in control.allTargets {
                    let actions = control.actions(forTarget: target, forControlEvent: .touchUpInside) ?? []
                    if actions.contains(where: { $0.lowercased().contains("done") }) {
                        control.isHidden = true
                        control.isUserInteractionEnabled = false
                    }
                }
            }
            hideDoneButton(in: subview)
        }
    }
}
