import SwiftUI
import UIKit
import AVKit
import AVFoundation
import VaultCore

/// The full-screen viewer. Black, chrome that gets out of the way, a swipe to
/// move between photos, a swipe down to leave, and pinch or double tap to zoom.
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

    /// The film handed to the system player, and the moment before it opens
    /// while the file is being decrypted.
    @State private var playback: Playback?
    @State private var preparingPlayback = false
    @State private var playbackFailed = false

    private struct Playback: Identifiable {
        let id = UUID()
        let url: URL
    }

    // Zoom and pan belong to the viewer, not to the page: only one page is on
    // screen at a time and the gestures that drive them sit on the container
    // around it, so the transform has to live at that same level.
    @State private var zoom = ZoomState()
    /// The heart flips with the tap and is put back if the write fails.
    @State private var favoriteOverride: Bool?
    @State private var dismissOffset: CGFloat = 0
    @State private var panStarted = false
    @State private var panAtDragStart: CGSize = .zero
    @State private var pinchBaseline: PinchBaseline?
    @GestureState private var pinching = false
    /// True while a downward pull is live. A cancelled pull never calls onEnded.
    @GestureState private var pulling = false
    /// The last size the container reported, so a pinch that is cancelled can
    /// still settle without the gesture value in hand.
    @State private var lastSize: CGSize = .zero
    /// Width over height of the picture as it is drawn, orientation already
    /// applied. The stored pixel size is the unrotated one, so it cannot be
    /// used to work out how far the picture may pan.
    @State private var pageAspect: CGFloat?
    /// Pictures this session already decoded, so coming back to one is instant
    /// instead of a second decrypt and downsample. Emptied when the viewer
    /// closes and when the app leaves the screen.
    @State private var decoded: [UUID: UIImage] = [:]
    /// The background walk that fills the cache around the page on screen.
    @State private var prepareTask: Task<Void, Never>?
    /// The ids whose cached picture is the full-size copy rather than the
    /// neighbour copy.
    @State private var fullQuality: Set<UUID> = []

    init(model: AppModel, startItem: VaultItem, items: [VaultItem]) {
        self._model = ObservedObject(wrappedValue: model)
        self.startItem = startItem
        self.items = items
        self._currentID = State(initialValue: startItem.id)
    }

    /// The order the swipe follows. Items deleted while the viewer is open
    /// drop out of it, so a swipe can never land on something already gone.
    private var pages: [VaultItem] {
        // The viewer is opened on the library, on a filtered album, and on
        // Recently Deleted. The valid set follows the context it was opened
        // in: a deleted item opened from المحذوفة must page through the
        // deleted items, not jump into the library.
        let valid: Set<UUID> = startItem.deletedAt != nil
            ? Set(model.deletedItems.map { $0.id })
            : Set(model.items.map { $0.id })
        let kept = items.filter { valid.contains($0.id) }
        if kept.isEmpty { return [startItem] }
        return kept
    }

    private var current: VaultItem {
        model.item(withID: currentID) ?? pages.first(where: { $0.id == currentID }) ?? startItem
    }

    /// The ids within one page of the one on screen. Worked out once per body
    /// pass: asking per page cost two full scans per page, which at two hundred
    /// photos is eighty thousand comparisons on every pinch update.
    private func neighbourIDs(of all: [VaultItem], at index: Int) -> Set<UUID> {
        guard all.indices.contains(index) else { return [] }
        var ids: Set<UUID> = [all[index].id]
        if index > 0 { ids.insert(all[index - 1].id) }
        if index + 1 < all.count { ids.insert(all[index + 1].id) }
        return ids
    }

    private var position: Int {
        (pages.firstIndex(where: { $0.id == currentID }) ?? 0) + 1
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Theme.viewer
                    .opacity(backdropOpacity)
                    .ignoresSafeArea()

                // The system pager does the turning. The page follows the
                // finger, the neighbour is already laid out, and nothing is
                // rebuilt or re-decoded on the way. The hand-written strip
                // before this is what made a swipe feel wrong.
                // One page list and one index per body pass. Every access to
                // `pages` filters the whole library, so asking per page was a
                // full scan per cell on every zoom update.
                let allPages = pages
                let here = allPages.firstIndex(where: { $0.id == currentID }) ?? 0
                let nearIDs = neighbourIDs(of: allPages, at: here)
                // The pager only needs the pages around the one on screen. A
                // swipe moves one page at a time, so fifty either side is far
                // more than a swipe can cover.
                let window = allPages[max(0, here - 50)...min(allPages.count - 1, here + 50)]
                TabView(selection: $currentID) {
                    ForEach(Array(window)) { item in
                        Group {
                            if nearIDs.contains(item.id) {
                                pageContent(for: item, in: size)
                            } else {
                                // TabView lays its pages out. Without this,
                                // opening the viewer on a library of two hundred
                                // photos asked for two hundred pictures at once.
                                Color.clear
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(width: size.width, height: size.height)
                // The pager turns every page, video pages included: a video's
                // page is its poster and a button now, and the film plays in
                // the system player rather than over the pager.
                .offset(y: dismissOffset)
                // Simultaneous, so the pager still gets the drag. It only acts
                // on a clearly vertical pull.
                .simultaneousGesture(dismissDrag(in: size))

                // A video's page is its poster and one button. The film plays
                // in the system player, full screen, and the viewer is exactly
                // where it was when the player closes. Only the button takes
                // the touch: the rest of the page still belongs to the pager
                // and to the pull that closes the viewer.
                if current.kind == .video {
                    playButton
                        .id(current.id)
                }

                // Zoomed in, this layer takes the touch: a pan moves the
                // picture instead of turning the page underneath it, and the
                // pinch and the double tap that take it back to fit live here
                // too. Not zoomed, the layer does not exist and the pager gets
                // every touch.
                if current.kind == .photo && zoom.isZoomed {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(panGesture(in: size))
                        .simultaneousGesture(pinchGesture(in: size, id: currentID))
                        .simultaneousGesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { _ in
                                    withAnimation(Theme.Motion.settle) { zoom = ZoomState() }
                                }
                                .exclusively(before: TapGesture(count: 1).onEnded {
                                    withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
                                })
                        )
                }

                chrome
                    .opacity(chromeVisible ? 1 : 0)
                    .allowsHitTesting(chromeVisible)
            }
            .frame(width: size.width, height: size.height)
            .onChange(of: pulling) { _, active in
                if !active {
                    withAnimation(Theme.Motion.settle) { dismissOffset = 0 }
                }
            }
            .onChange(of: pinching) { _, active in
                if !active {
                    pinchBaseline = nil
                    // A cancelled pinch left the photo wherever it was, half
                    // scaled.
                    if lastSize != .zero { settleZoom(in: lastSize) }
                }
            }
            .onChange(of: currentID) { _, _ in
                favoriteOverride = nil
                zoom = ZoomState()
                pinchBaseline = nil
                panStarted = false
                // The picture may already be in the cache, in which case no
                // decode will run and the pan limits would stay nil: a
                // landscape photo could then be dragged into the black bars.
                if let held = decoded[currentID] {
                    pageAspect = held.size.height > 0 ? held.size.width / held.size.height : nil
                } else {
                    pageAspect = nil
                }
                prepareAroundCurrent()
            }
            .onAppear {
                lastSize = size
                prepareAroundCurrent()
            }

            .onChange(of: size) { _, new in lastSize = new }
        }
        // The viewer is left to right on purpose: in an RTL container SwiftUI
        // mirrors offset(x:) and the drag translation, and the photo then moves
        // against the finger. Set here, inside the viewer, so no call site can
        // present it in the wrong direction.
        .environment(\.layoutDirection, .leftToRight)
        // The container keeps the safe area so the chrome can sit inside it;
        // the backdrop and the video page still paint edge to edge on their
        // own. With ignoresSafeArea here the chrome's safeAreaPadding resolved
        // to zero and the close button sat under the notch.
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
            // Leaving the app is a lock in everything but name: the pictures
            // do not stay decoded in memory behind the scrim.
            if phase != .active {
                prepareTask?.cancel()
                prepareTask = nil
                decoded.removeAll()
                fullQuality.removeAll()
            }
        }
        .onDisappear {
            // The session belongs to the viewer: a page turning off used to
            // deactivate it after the next page had activated it, and the
            // second video played silent.
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            prepareTask?.cancel()
            prepareTask = nil
            decoded.removeAll()
            fullQuality.removeAll()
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
        .alert(T.share, isPresented: $shareFailed) {
            Button(T.ok) { shareFailed = false }
        } message: {
            Text(T.shareFailed)
        }
        // The film, in Apple's player, with its own transport and its own
        // zoom. Built when it opens and torn down when it closes.
        .fullScreenCover(item: $playback, onDismiss: {
            // A dismissal that did not come from our own button (the system's
            // Done, a system gesture) leaves the item set, and the cover would
            // come straight back.
            playback = nil
        }) { request in
            ZStack {
                Theme.viewer.ignoresSafeArea()
                SystemPlayerScreen(url: request.url)
                    .ignoresSafeArea()
                playerClose
            }
            .preferredColorScheme(.dark)
            .overlay {
                if scenePhase != .active || captured {
                    PrivacyScrimView(captured: captured)
                        .ignoresSafeArea()
                }
            }
        }
        .alert(T.errorTitle, isPresented: $playbackFailed) {
            Button(T.ok) { playbackFailed = false }
        } message: {
            Text(T.couldNotOpen)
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
        let fade = max(0, min(1, 1 - Double(abs(dismissOffset)) / 400))
        return chromeVisible ? 1 : 0.96 * fade + 0.04
    }

    // MARK: - Page content

    @ViewBuilder
    private func pageContent(for item: VaultItem, in size: CGSize) -> some View {
        if item.kind == .video {
            // A video's still is a poster: AVPlayerViewController draws black
            // inside a scaled or offset hierarchy, and a neighbour's soundtrack
            // played off screen.
            ThumbPoster(loader: model.thumbnails, item: item)
        } else {
            // The same view, the same size, for the page on screen and for its
            // neighbours. Nothing about a page changes when it becomes the
            // current one, so there is nothing to rebuild, nothing to decode
            // again, and no spinner between one photo and the next.
            PhotoPage(model: model,
                      item: item,
                      cachedImage: decoded[item.id],
                      wantsFullSize: item.id == currentID) { id, image in
                remember(image, for: id, full: id == currentID)
                guard id == currentID else { return }
                pageAspect = image.size.height > 0 ? image.size.width / image.size.height : nil
            }
            // The zoom belongs to the page on screen: on the container it
            // carried the neighbours along with it.
            .scaleEffect(item.id == currentID ? zoom.scale : 1)
            .offset(x: item.id == currentID ? zoom.offset.width : 0,
                    y: item.id == currentID ? zoom.offset.height : 0)
            .simultaneousGesture(pinchGesture(in: size, id: item.id))
            .gesture(taps(in: size, id: item.id))
        }
    }

    /// What gets decoded before the finger moves, in order.
    ///
    /// The page on screen and the two beside it are decoded at the full size,
    /// so arriving on one of them never shows a smaller copy first. The two
    /// after those are decoded at the neighbour size. One task walks the list
    /// in order, so five decodes never land on the CPU at the same moment.
    private func prepareAroundCurrent() {
        prepareTask?.cancel()
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return }

        var jobs: [(item: VaultItem, pixels: Int)] = []
        func add(_ offset: Int, _ pixels: Int) {
            let i = index + offset
            guard pages.indices.contains(i) else { return }
            let item = pages[i]
            guard item.kind == .photo else { return }
            if jobs.contains(where: { $0.item.id == item.id && $0.pixels >= pixels }) { return }
            jobs.append((item, pixels))
        }
        add(0, PhotoPage.fullPixelSize)
        add(1, PhotoPage.fullPixelSize)
        add(-1, PhotoPage.fullPixelSize)
        add(1, PhotoPage.pixelSize)
        add(-1, PhotoPage.pixelSize)
        add(2, PhotoPage.pixelSize)
        add(-2, PhotoPage.pixelSize)
        guard !jobs.isEmpty else { return }

        let model = self.model
        prepareTask = Task.detached(priority: .userInitiated) {
            for job in jobs {
                if Task.isCancelled { return }
                let full = job.pixels > PhotoPage.pixelSize
                let held = await MainActor.run { () -> Bool in
                    guard decoded[job.item.id] != nil else { return false }
                    return !full || fullQuality.contains(job.item.id)
                }
                if held { continue }
                guard let data = model.mediaData(for: job.item.id),
                      let scaled = MediaProbe.downsampledImage(data, maxPixelSize: job.pixels) else { continue }
                let picture = UIImage(cgImage: scaled)
                if Task.isCancelled { return }
                await MainActor.run { remember(picture, for: job.item.id, full: full) }
            }
        }
    }

    /// Keeps at most six pictures. A smaller copy never replaces a full one,
    /// and what leaves first is whatever is furthest from the page on screen,
    /// then a full-size copy that is not the page on screen.
    private func remember(_ image: UIImage, for id: UUID, full: Bool) {
        if !full, fullQuality.contains(id) { return }
        decoded[id] = image
        if full { fullQuality.insert(id) } else { fullQuality.remove(id) }

        while decoded.count > 6 {
            let near = Set(nearIDs())
            if let far = decoded.keys.first(where: { !near.contains($0) }) {
                drop(far)
                continue
            }
            if let big = decoded.keys.first(where: { $0 != currentID && fullQuality.contains($0) }) {
                drop(big)
                continue
            }
            if let other = decoded.keys.first(where: { $0 != currentID }) {
                drop(other)
                continue
            }
            break
        }
    }

    private func drop(_ id: UUID) {
        decoded.removeValue(forKey: id)
        fullQuality.remove(id)
    }

    /// The ids within two pages of the one on screen.
    private func nearIDs() -> [UUID] {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return [currentID] }
        return (-2...2).compactMap { offset in
            let i = index + offset
            return pages.indices.contains(i) ? pages[i].id : nil
        }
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
                Spacer(minLength: 0)
                Button {
                    Theme.Haptics.tap()
                    // The write goes through a background queue and the grid
                    // reloads after it; without this the heart sat still for a
                    // moment after the tap and looked dead.
                    favoriteOverride = !shownFavorite
                    model.toggleFavorite(current.id)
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
                // The modifiers belong to the HStack. Outside the if they were
                // attached to the if itself, which a ViewBuilder does not allow.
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
            .background(Circle().fill(Color.white.opacity(0.10)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    // MARK: - Gestures

    /// Double tap zooms, single tap toggles the chrome, and the two never both
    /// fire: as two separate gestures a double tap also ran the single twice.
    private func taps(in size: CGSize, id: UUID) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                guard id == currentID else { return }
                toggleZoom(at: value.location, in: size)
            }
            .exclusively(before: TapGesture(count: 1).onEnded {
                guard id == currentID else { return }
                withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
            })
    }

    private func pinchGesture(in size: CGSize, id: UUID) -> some Gesture {
        MagnifyGesture()
            .updating($pinching) { _, state, _ in state = true }
            .onChanged { value in
                guard id == currentID else { return }
                applyPinch(value, in: size)
            }
            .onEnded { _ in
                guard id == currentID else { return }
                pinchBaseline = nil
                settleZoom(in: size)
            }
    }

    /// Swipe down to leave. It is simultaneous with the pager and only acts on
    /// a pull that is clearly vertical, so the two never fight.
    private func dismissDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($pulling) { _, state, _ in state = true }
            .onChanged { value in
                guard !zoom.isZoomed, current.kind == .photo else { return }
                let dx = abs(value.translation.width)
                let dy = value.translation.height
                guard dy > 0, dy > dx * 1.5 else {
                    // The pull lost the axis: put the page back instead of
                    // freezing it where the finger left it.
                    dismissOffset = 0
                    return
                }
                dismissOffset = dy
            }
            .onEnded { value in
                let dx = abs(value.translation.width)
                let dy = value.translation.height
                guard !zoom.isZoomed, current.kind == .photo, dy > 0, dy > dx * 1.5 else {
                    withAnimation(Theme.Motion.settle) { dismissOffset = 0 }
                    return
                }
                let pull = max(dy, value.predictedEndTranslation.height)
                if pull > 160 {
                    dismiss()
                } else {
                    withAnimation(Theme.Motion.settle) { dismissOffset = 0 }
                }
            }
    }

    /// Panning a zoomed picture, inside its own edges.
    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if !panStarted {
                    panStarted = true
                    panAtDragStart = zoom.offset
                }
                let moved = CGSize(width: panAtDragStart.width + value.translation.width,
                                   height: panAtDragStart.height + value.translation.height)
                zoom.offset = clamped(moved, scale: zoom.scale, in: size)
            }
            .onEnded { _ in
                panStarted = false
                settleZoom(in: size)
            }
    }

    /// Pinch keeps the point between the fingers where it is and grows the photo
    /// around it, the way Photos does, instead of always growing from the centre.
    private func applyPinch(_ value: MagnifyGesture.Value, in size: CGSize) {
        guard current.kind == .photo else { return }
        if pinchBaseline == nil {
            pinchBaseline = PinchBaseline(scale: zoom.scale,
                                          offset: zoom.offset,
                                          anchor: value.startAnchor)
        }
        guard let base = pinchBaseline else { return }

        let target = min(ZoomState.maximum, max(1, base.scale * value.magnification))
        // The anchor as a distance from the centre of the screen.
        let anchor = CGPoint(x: (base.anchor.x - 0.5) * size.width,
                             y: (base.anchor.y - 0.5) * size.height)
        // Whatever sits under the anchor must not crawl away as the scale
        // changes: offset = anchor - (anchor - offset) * newScale / oldScale.
        let ratio = target / base.scale
        let moved = CGSize(width: anchor.x - (anchor.x - base.offset.width) * ratio,
                           height: anchor.y - (anchor.y - base.offset.height) * ratio)

        zoom = ZoomState(scale: target, offset: clamped(moved, scale: target, in: size))
    }

    private func settleZoom(in size: CGSize) {
        if zoom.scale < 1.02 {
            withAnimation(Theme.Motion.settle) { zoom = ZoomState() }
        } else {
            let settled = ZoomState(scale: min(ZoomState.maximum, zoom.scale),
                                    offset: clamped(zoom.offset, scale: zoom.scale, in: size))
            withAnimation(Theme.Motion.settle) { zoom = settled }
        }
    }

    private func toggleZoom(at point: CGPoint, in size: CGSize) {
        guard current.kind == .photo else { return }
        withAnimation(Theme.Motion.settle) {
            if zoom.isZoomed {
                zoom = ZoomState()
                return
            }
            let target = ZoomState.doubleTapScale
            // Centre the tapped point: its position is offset + scale * point,
            // and it must land on the middle of the screen.
            let fromCentre = CGPoint(x: point.x - size.width / 2,
                                     y: point.y - size.height / 2)
            let moved = CGSize(width: -fromCentre.x * target,
                               height: -fromCentre.y * target)
            zoom = ZoomState(scale: target, offset: clamped(moved, scale: target, in: size))
        }
    }

    /// How far the photo may travel before one of its edges would leave the
    /// screen. Zero on an axis it does not fill, so it stays centred there.
    private func clamped(_ offset: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let fitted = fittedSize(in: size)
        let limitX = max(0, (fitted.width * scale - size.width) / 2)
        let limitY = max(0, (fitted.height * scale - size.height) / 2)
        return CGSize(width: min(limitX, max(-limitX, offset.width)),
                      height: min(limitY, max(-limitY, offset.height)))
    }

    /// The size the picture actually draws at: the container, scaled to fit.
    private func fittedSize(in size: CGSize) -> CGSize {
        guard let aspect = pageAspect, aspect > 0, size.height > 0 else { return size }
        if size.width / size.height > aspect {
            // Taller than the screen: full height, black bars at the sides.
            return CGSize(width: size.height * aspect, height: size.height)
        }
        // Wider than the screen: full width, black bars top and bottom.
        return CGSize(width: size.width, height: size.width / aspect)
    }

    /// The video page's one control. The poster behind it is already drawn by
    /// the pager, so this is the whole of the video page.
    private var playButton: some View {
        Button {
            Theme.Haptics.tap()
            startPlayback()
        } label: {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 76, height: 76)
                if preparingPlayback {
                    ProgressView()
                        .tint(Theme.onViewer)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.onViewer)
                        // The triangle reads off centre in a circle without it.
                        .offset(x: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(preparingPlayback)
        .accessibilityLabel(T.playVideo)
    }

    /// The system player's own Done button only appears when the player
    /// presents itself, and this one is inside our cover, so the way out is
    /// ours. It sits in the trailing corner, the one the system's own controls
    /// leave free.
    private var playerClose: some View {
        VStack {
            HStack {
                Spacer(minLength: 0)
                Button {
                    playback = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.onViewer)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(T.close)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.top, Theme.Space.s)
    }

    /// A film has to be decrypted to a file before it can play, so the button
    /// says it is working and the player opens the moment the file is there.
    private func startPlayback() {
        guard !preparingPlayback else { return }
        let item = current
        guard item.kind == .video else { return }
        preparingPlayback = true
        let model = self.model
        Task {
            let url = await Task.detached(priority: .userInitiated) {
                model.playbackURL(for: item)
            }.value
            preparingPlayback = false
            guard let url else {
                playbackFailed = true
                return
            }
            playback = Playback(url: url)
        }
    }

    private func deleteCurrent() {
        let id = current.id
        let index = pages.firstIndex(where: { $0.id == id }) ?? 0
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

// MARK: - Zoom

/// Zoom and pan for the page on screen, always inside the photo's own edges.
private struct ZoomState: Equatable {
    static let maximum: CGFloat = 4
    static let doubleTapScale: CGFloat = 2.5

    var scale: CGFloat = 1
    var offset: CGSize = .zero

    var isZoomed: Bool { scale > 1.01 }
}

/// Where a pinch began, so every update is measured from it rather than from the
/// previous update. Without this the scale creeps when a gesture is cancelled.
private struct PinchBaseline {
    let scale: CGFloat
    let offset: CGSize
    let anchor: UnitPoint
}

// MARK: - Pages

/// The still that stands in for a page that is not the one on screen. It keeps
/// the decoded thumbnail in its own state: the loader is a cache, not an
/// observable, so a version that read `cached` inline never drew anything
/// unless the image happened to be warm already.
struct ThumbPoster: View {
    let loader: ThumbnailLoader
    let item: VaultItem

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            if let cached = loader.cached(item.id) {
                image = cached
                return
            }
            loader.load(item.id) { loaded in
                if let loaded { image = loaded }
            }
        }
    }
}

/// A page that is not the one on screen: decoded at 1600, kept in the viewer's
/// cache, and never decoded at the full size.
/// One photo page, at one size, for the page on screen and for its
/// neighbours alike.
///
/// The picture itself lives in the viewer's cache, not in this view: a page
/// that becomes current is the same view with the same picture in hand, so
/// there is no second decode and no spinner between one photo and the next.
struct PhotoPage: View {
    /// The neighbour copy. A 430pt screen at 3x is 1290px, so 1600 is already
    /// sharp on screen.
    static let pixelSize = 1600
    /// The copy for the page on screen: sharp at 1.5x zoom and beyond.
    static let fullPixelSize = 2400

    @ObservedObject var model: AppModel
    let item: VaultItem
    /// The picture, when this session already decoded it. It may be the
    /// neighbour copy; the viewer replaces it with the full one in place.
    var cachedImage: UIImage?
    /// True for the page on screen: its copy is decoded at the full size.
    var wantsFullSize: Bool = false
    /// Called once a picture has been decoded, so the viewer can keep it.
    let onLoaded: (UUID, UIImage) -> Void

    @State private var failed = false

    var body: some View {
        Group {
            if let cachedImage {
                Image(uiImage: cachedImage)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                VStack(spacing: Theme.Space.s) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 26, weight: .light))
                    Text(T.couldNotOpen)
                        .font(Theme.Text.footnote)
                }
                .foregroundStyle(Theme.onViewerSecondary)
            } else {
                ProgressView()
                    .tint(Theme.onViewerSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Keyed on the photo alone: becoming the current page does not restart
        // this, and a picture already in the cache skips it altogether.
        .task(id: "\(item.id)-\(wantsFullSize)-\(cachedImage == nil)") {
            // Nothing to do when the viewer already has a picture for this
            // page, which is the normal case: it was prepared before the swipe.
            guard cachedImage == nil, !failed else { return }
            let model = self.model
            let id = item.id
            let pixels = wantsFullSize ? PhotoPage.fullPixelSize : PhotoPage.pixelSize
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = model.mediaData(for: id),
                      let scaled = MediaProbe.downsampledImage(data, maxPixelSize: pixels) else { return nil }
                return UIImage(cgImage: scaled)
            }.value
            guard !Task.isCancelled else { return }
            if let picture = decoded {
                onLoaded(id, picture)
            } else {
                failed = true
            }
        }
    }
}
