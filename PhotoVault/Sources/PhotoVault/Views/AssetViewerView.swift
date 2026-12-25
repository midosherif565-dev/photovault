import SwiftUI
import UIKit
import AVFoundation
import VaultCore

/// The full-screen viewer: black, chrome that gets out of the way, a swipe to
/// move between assets, a swipe down to leave, and a pinch or a double tap to
/// zoom a photo.
///
/// The pages themselves are UIKit. A SwiftUI page container cannot recycle its
/// pages and cannot say when a page entered the window, and both of those are
/// what made the swipe stutter: `ViewerPager` owns a paging `UIScrollView` with
/// a fixed ring of five reused pages, decodes each picture at the size it is
/// drawn, and moves one video surface onto whichever page is showing a film.
struct AssetViewerView: View {
    @ObservedObject var model: AppModel
    let startItem: VaultItem
    let items: [VaultItem]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// The scrim lives on RootView, and this cover sits above RootView, so the
    /// app switcher snapshot of an open photo was the photo. Repeated here.
    @State private var captured = UIScreen.main.isCaptured

    @State private var currentID: UUID
    @State private var chromeVisible = true
    @State private var confirmDelete = false
    @State private var confirmPurgeCurrent = false
    /// What the save button is doing. The viewer is a full screen cover, so the
    /// library's notice bar and alert are both behind it: without this the
    /// button was silent on success and on failure.
    @State private var exportState: ExportState = .idle

    private enum ExportState: Equatable { case idle, working, saved, failed }

    /// A decrypted copy handed to the system share sheet, and the warning
    /// shown when that copy could not be made.
    @State private var shareItem: SharePayload?
    /// Preparing the decrypted copy for the share sheet takes as long as the
    /// file is big, so the button carries a state.
    @State private var shareState: ShareState = .idle
    @State private var lastShareURL: URL?

    private enum ShareState: Equatable { case idle, working }
    @State private var shareFailed = false

    private struct SharePayload: Identifiable {
        let id = UUID()
        let url: URL
    }

    /// The heart flips with the tap and is put back if the write fails.
    @State private var favoriteOverride: Bool?
    @State private var favoriteFailed = false
    /// How far the dismiss drag has travelled: 0 at rest, 1 at the threshold.
    @State private var dismissProgress: CGFloat = 0

    init(model: AppModel, startItem: VaultItem, items: [VaultItem]) {
        self._model = ObservedObject(wrappedValue: model)
        self.startItem = startItem
        self.items = items
        self._currentID = State(initialValue: startItem.id)
    }

    /// The strip the viewer turns through, worked out when the vault changes
    /// instead of on every body pass.
    @State private var strip: [VaultItem] = []
    /// Where the page on screen sits in the strip.
    @State private var stripIndex: Int = 0

    /// The order the swipe follows. Items deleted while the viewer is open drop
    /// out of it, so a swipe can never land on something already gone.
    private var pages: [VaultItem] {
        strip.isEmpty ? [startItem] : strip
    }

    /// Rebuilds the strip. Called when the viewer opens and whenever the vault
    /// changes underneath it, never from a layout pass.
    private func rebuildStrip() {
        // The viewer is opened on the library, on a filtered album, and on
        // Recently Deleted. The valid set follows the context it was opened
        // in: a deleted item opened from المحذوفة must page through the
        // deleted items, not jump into the library.
        let valid: Set<UUID> = startItem.deletedAt != nil
            ? Set(model.deletedItems.map { $0.id })
            : Set(model.items.map { $0.id })
        let kept = items.filter { valid.contains($0.id) }
        strip = kept.isEmpty ? [startItem] : kept
        settleOnCurrentPage()
    }

    /// Keeps the position in step with the page on screen, and starts the
    /// decrypted copies for the films either side.
    private func settleOnCurrentPage() {
        let found = strip.firstIndex(where: { $0.id == currentID })
        stripIndex = found ?? min(stripIndex, max(0, strip.count - 1))
        prepareNeighbours()
    }

    /// Writes out the files for the pages either side of this one, so arriving
    /// on a video never waits for a decrypt. Off the main thread, and only for
    /// the pages a swipe can actually reach.
    private func prepareNeighbours() {
        guard !strip.isEmpty else { return }
        for offset in [-1, 1] {
            let index = stripIndex + offset
            guard strip.indices.contains(index) else { continue }
            model.preparePlayback(for: strip[index])
        }
    }

    private var current: VaultItem {
        // A dictionary lookup, not a scan: this is read on every body pass.
        model.item(withID: currentID) ?? startItem
    }

    private var position: Int {
        stripIndex + 1
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Theme.viewer
                    .opacity(backdropOpacity)
                    .ignoresSafeArea()

                ViewerPager(model: model,
                            items: pages,
                            startID: currentID,
                            onItemChange: { id in
                                guard id != currentID else { return }
                                currentID = id
                                favoriteOverride = nil
                            },
                            onPhotoTap: {
                                withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
                            },
                            onDismissProgress: { progress in
                                dismissProgress = progress
                            },
                            onDismiss: { dismiss() })
                    .frame(width: size.width, height: size.height)
                    .ignoresSafeArea()

                chrome
                    .opacity(chromeVisible ? 1 : 0)
                    .allowsHitTesting(chromeVisible)
                    // Faded out is not gone: the buttons were still in the
                    // VoiceOver tree while he could not see or tap them.
                    .accessibilityHidden(!chromeVisible)
                    .scaleEffect(1 - 0.45 * dismissProgress, anchor: .center)
            }
            .frame(width: size.width, height: size.height)
            .onAppear {
                if strip.isEmpty { rebuildStrip() }
                // The pictures come out of the vault's own encrypted files: the
                // viewer never reads the photo library.
                ViewerImageStore.shared.provider = { [weak model = self.model] id in
                    model?.mediaData(for: id)
                }
            }
            .onChange(of: currentID) { _, _ in
                settleOnCurrentPage()
            }
            .onChange(of: model.items) { _, _ in
                rebuildStrip()
            }
            .onChange(of: model.deletedItems) { _, _ in
                rebuildStrip()
            }
        }
        // The viewer is left to right on purpose: in an RTL container SwiftUI
        // mirrors offset(x:) and the drag translation, and the photo then moves
        // against the finger. Set here, inside the viewer, so no call site can
        // present it in the wrong direction.
        .environment(\.layoutDirection, .leftToRight)
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(.hidden)
        // The zoom navigation transition brings its own pinch-to-dismiss, which
        // competes with pinch-to-zoom for the same gesture. The viewer dismisses
        // itself with its own swipe, so turn the system one off.
        .interactiveDismissDisabled()
        // The viewer is black in both themes. Without this the status bar drew
        // dark glyphs on black in the light theme, and the caption's material
        // went beige with white text on it.
        .preferredColorScheme(.dark)
        .overlay {
            if scenePhase != .active || captured {
                PrivacyScrimView(captured: captured)
                    .ignoresSafeArea()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = UIScreen.main.isCaptured
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app is a lock in everything but name: the pictures do
            // not stay decoded in memory behind the scrim, and nothing keeps
            // playing.
            if phase != .active {
                ViewerImageStore.shared.clear()
                ViewerPosterStore.shared.clear()
                SharedVideoPlayer.shared.pause()
            }
        }
        .onDisappear {
            ViewerImageStore.shared.provider = nil
            ViewerImageStore.shared.clear()
            ViewerPosterStore.shared.clear()
            SharedVideoPlayer.shared.recycle()
            VideoAudio.deactivate()
        }
        .sheet(item: $shareItem, onDismiss: {
            // A decrypted copy left in tmp until the vault closes outlives its
            // reason.
            if let url = lastShareURL {
                try? FileManager.default.removeItem(at: url)
                lastShareURL = nil
            }
        }) { payload in
            ShareSheet(items: [payload.url])
        }
        // One alert on this view, not two: SwiftUI keeps one of two alerts
        // attached to the same view and the other never shows.
        .alert(favoriteFailed ? T.errorTitle : T.share,
               isPresented: Binding(get: { shareFailed || favoriteFailed },
                                    set: { shown in
                                        if !shown {
                                            shareFailed = false
                                            favoriteFailed = false
                                        }
                                    })) {
            Button(T.ok) {
                shareFailed = false
                favoriteFailed = false
            }
        } message: {
            Text(favoriteFailed ? T.favoriteFailed : T.shareFailed)
        }
        .confirmationDialog(T.purgeForeverTitle,
                            isPresented: $confirmPurgeCurrent,
                            titleVisibility: .visible) {
            Button(T.deleteForever, role: .destructive) {
                let id = current.id
                model.purge(id)
                Theme.Haptics.warning()
                dismiss()
            }
            Button(T.cancel, role: .cancel) {}
        } message: {
            Text(T.purgeForeverBody)
        }
    }

    private var backdropOpacity: Double {
        chromeVisible ? 1 : 0.96 * (1 - Double(dismissProgress)) + 0.04
    }

    // MARK: - Chrome

    private var chrome: some View {
        // The controls are Arabic UI: put them back in the direction the rest of
        // the app uses, even though the container that moves the photo is LTR.
        chromeContent
            .environment(\.layoutDirection, .rightToLeft)
    }

    private var chromeContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                Button {
                    dismiss()
                } label: {
                    chromeButton(symbol: "xmark")
                }
                .accessibilityLabel(T.close)
                Spacer(minLength: 0)

                Button {
                    Theme.Haptics.tap()
                    // The write goes through a background queue and the grid
                    // reloads after it; without this the heart sat still for a
                    // moment after the tap and looked dead.
                    favoriteOverride = !shownFavorite
                    // The heart is flipped before the write lands. If the write
                    // fails it goes back and the viewer says why, instead of a
                    // flipped heart over an error drawn behind this cover.
                    model.toggleFavorite(current.id) { ok in
                        if !ok {
                            favoriteOverride = nil
                            favoriteFailed = true
                        }
                    }
                } label: {
                    chromeButton(symbol: shownFavorite ? "heart.fill" : "heart",
                                 tint: shownFavorite ? Theme.accentBright : Theme.onViewer)
                }
                .accessibilityLabel(shownFavorite ? T.unfavorite : T.addFavorite)
                Button {
                    guard exportState != .working else { return }
                    let id = current.id
                    exportState = .working
                    Task {
                        let ok = await model.exportToLibraryReporting(id)
                        exportState = ok ? .saved : .failed
                        if ok { Theme.Haptics.success() } else { Theme.Haptics.failure() }
                        try? await Task.sleep(for: .seconds(2))
                        if exportState != .working { exportState = .idle }
                    }
                } label: {
                    chromeButton(symbol: exportState == .saved ? "checkmark"
                                 : exportState == .failed ? "exclamationmark.triangle"
                                 : "arrow.down.to.line",
                                 tint: exportState == .failed ? Theme.danger : Theme.onViewer)
                }
                .disabled(exportState == .working)
                .accessibilityLabel(exportState == .saved ? T.savedToPhotos : T.saveToPhotos)
                // Sharing decrypts a whole file first. Without a state the
                // button looked dead for as long as that took.
                if current.deletedAt == nil {
                    Button {
                        guard shareState != .working else { return }
                        Theme.Haptics.tap()
                        shareState = .working
                        let item = current
                        Task.detached(priority: .userInitiated) {
                            let url = model.shareURL(for: item)
                            await MainActor.run {
                                shareState = .idle
                                if let url {
                                    lastShareURL = url
                                    shareItem = SharePayload(url: url)
                                } else {
                                    shareFailed = true
                                }
                            }
                        }
                    } label: {
                        if shareState == .working {
                            ProgressView()
                                .tint(Theme.onViewer)
                                .frame(width: 38, height: 38)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                                .frame(width: 44, height: 44)
                        } else {
                            chromeButton(symbol: "square.and.arrow.up")
                        }
                    }
                    .disabled(shareState == .working)
                    .accessibilityLabel(T.share)
                }
                if current.deletedAt != nil {
                    // Tapping a photo in Recently Deleted used to open a
                    // question, never the photo. It opens here now, and the
                    // chrome offers the one action that screen has.
                    Button {
                        Theme.Haptics.success()
                        model.restore(current.id)
                        dismiss()
                    } label: {
                        chromeButton(symbol: "arrow.uturn.backward")
                    }
                    .accessibilityLabel(T.restoreItem)
                    Button(role: .destructive) {
                        confirmPurgeCurrent = true
                    } label: {
                        chromeButton(symbol: "trash.fill", tint: Theme.danger)
                    }
                    .accessibilityLabel(T.deleteForever)
                } else {
                    Button {
                        confirmDelete = true
                    } label: {
                        chromeButton(symbol: "trash")
                    }
                    .accessibilityLabel(T.deleteThis)
                    .confirmationDialog(T.deleteQuestion,
                                        isPresented: $confirmDelete,
                                        titleVisibility: .visible) {
                        Button(T.delete, role: .destructive) { deleteCurrent() }
                        Button(T.cancel, role: .cancel) {}
                    } message: {
                        Text(T.deleteMovedNote)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.top, Theme.Space.xs)

            Spacer(minLength: 0)

            if current.kind == .photo {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Format.relativeDay(current.capturedAt))
                            .font(Theme.Text.label)
                            .foregroundStyle(Theme.onViewer)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(captionDetail)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.onViewerSecondary)
                            .environment(\.layoutDirection, .leftToRight)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                    if pages.count > 1 {
                        Text("\(position) / \(pages.count)")
                            .font(Theme.Text.mono)
                            .foregroundStyle(Theme.onViewerSecondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                        )
                )
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.l)
            }
        }
    }

    private var shownFavorite: Bool {
        favoriteOverride ?? current.isFavorite
    }

    private var captionDetail: String {
        var parts: [String] = [Format.time(current.capturedAt), Format.bytes(current.byteSize)]
        if let size = Format.dimensions(width: current.pixelWidth, height: current.pixelHeight) {
            parts.append(size)
        }
        return parts.joined(separator: "  ·  ")
    }

    private func chromeButton(symbol: String, tint: Color = Theme.onViewer) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            // The circle is 38 and the touch target is 44: the background goes
            // on the small frame and the padding around it makes the target.
            .frame(width: 38, height: 38)
            // White on a 10% white disc was 1:1 against a bright photo. A dark
            // disc under it keeps the symbol readable on anything.
            .background(Circle().fill(Color.black.opacity(0.35)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func deleteCurrent() {
        let id = current.id
        let index = stripIndex
        model.delete(id)
        Theme.Haptics.warning()
        let remaining = pages.filter { $0.id != id }
        if remaining.isEmpty {
            dismiss()
        } else {
            let next = min(index, remaining.count - 1)
            currentID = remaining[next].id
        }
    }
}
