import AVKit
import AVFoundation
import SwiftUI

/// The player, with our controls instead of the system ones.
///
/// The system bar fought the viewer for the same touches and sat where the
/// caption sits, so the chrome is ours: this view draws no controls, and the
/// page around it drives play and pause. It plays only while the page is the
/// one on screen, and it is dismantled when that stops being true.
struct VideoPlayerView: UIViewControllerRepresentable {
    let url: URL
    var isCurrent: Bool = true
    /// What the person asked for, not what the player happens to be doing. A
    /// re-render used to call play() again and undo a pause.
    var wantsPlayback: Bool = true
    var onProgress: (Double) -> Void = { _ in }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: url)
        controller.player = player
        controller.showsPlaybackControls = false
        controller.updatesNowPlayingInfoCenter = false
        controller.allowsPictureInPicturePlayback = false
        controller.allowsVideoFrameAnalysis = false
        controller.videoGravity = .resizeAspect
        context.coordinator.player = player
        context.coordinator.observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { time in
                let duration = player.currentItem?.duration.seconds ?? 0
                guard duration.isFinite, duration > 0 else { return }
                onProgress(min(1, max(0, time.seconds / duration)))
            }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        guard let player = controller.player else { return }
        if isCurrent && wantsPlayback {
            if player.rate == 0 { player.play() }
        } else if player.rate != 0 {
            player.pause()
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        if let observer = coordinator.observer {
            coordinator.player?.removeTimeObserver(observer)
        }
        coordinator.observer = nil
        coordinator.player?.pause()
        coordinator.player = nil
        controller.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVPlayer?
        var observer: Any?
    }
}
