import SwiftUI
import AVKit
import AVFoundation

/// The film, in Apple's own player, full screen.
///
/// The viewer keeps a page for a video — its poster and one button — and hands
/// the film itself to the system player, so the transport, the scrubbing and
/// the full screen button are the ones the phone already has. Nothing is left
/// running behind the cover: the player is built when it opens and torn down
/// when it closes, and the audio session goes with it.
struct SystemPlayerScreen: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        // Without this the silent switch mutes a video the user asked for.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        // AirPlay would send the decrypted film to another screen. The vault
        // keeps it on this phone.
        player.allowsExternalPlayback = false

        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = false
        controller.updatesNowPlayingInfoCenter = false
        // The cover is already the whole screen; the player does not need to
        // take over the presentation as well.
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
        controller.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
