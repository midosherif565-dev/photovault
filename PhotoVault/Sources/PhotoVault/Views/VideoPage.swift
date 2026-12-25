import SwiftUI
import UIKit
import VaultCore

/// A video's page in the viewer.
///
/// The film is the page: it plays as soon as the page is the one on screen, it
/// stops the moment it is not, and it goes with the page when the page changes.
/// The page's swipes come from the player's own recognizers, because the player
/// owns every touch over it.
struct VideoPage: View {
    @ObservedObject var model: AppModel
    let item: VaultItem
    var onStep: (Bool) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    @Environment(\.scenePhase) private var scenePhase
    @State private var url: URL?
    /// A video is decrypted to a file before it plays, and that can fail. The
    /// spinner used to turn for ever with nothing to say.
    @State private var failed = false
    @State private var exportGeneration = 0

    /// The page only exists while it is the page on screen, so the film runs
    /// whenever the app is in front. Going to another page dismantles it.
    private var playing: Bool {
        scenePhase == .active
    }

    var body: some View {
        Group {
            if let url {
                InlinePlayer(url: url,
                             playing: playing,
                             onStep: onStep,
                             onDismiss: onDismiss)
                    .ignoresSafeArea()
            } else if failed {
                VStack(spacing: Theme.Space.s) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28, weight: .regular))
                    Text(T.couldNotOpen)
                        .font(Theme.Text.footnote)
                }
                .foregroundStyle(Theme.onViewerSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: Theme.Space.s) {
                    ProgressView().tint(Theme.onViewerSecondary)
                    Text(T.preparingVideo)
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.onViewerSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(item.id)-\(exportGeneration)") {
            guard url == nil else { return }
            let model = self.model
            let item = self.item
            let exported: URL? = await Task.detached(priority: .userInitiated) { () -> URL? in
                model.playbackURL(for: item)
            }.value
            url = exported
            failed = exported == nil
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // The exported copy can be gone after a trip to another app. Put the
            // page back to loading so the task exports it again, instead of
            // leaving a player pointing at a file that no longer exists.
            guard let current = url,
                  !FileManager.default.fileExists(atPath: current.path) else { return }
            url = nil
            failed = false
            exportGeneration += 1
        }
    }
}
