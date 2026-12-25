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
    @State private var shareFailed = false

    private struct SharePayload: Identifiable {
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

    /// The page on screen, and the two either side of it.
    private func isNearCurrent(_ item: VaultItem) -> Bool {
        guard let index = pages.firstIndex(where: { $0.id == currentID }),
              let mine = pages.firstIndex(where: { $0.id == item.id }) else { return false }
        return abs(mine - index) <= 1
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
                TabView(selection: $currentID) {
                    ForEach(pages) { item in
                        Group {
                            if isNearCurrent(item) {
                                pageContent(for: item, isCurrent: item.id == currentID, in: size)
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
                // Over a video the player handles the swipe itself; letting the
                // pager turn as well would skip two pages.
                .disabled(current.kind == .video)
                .offset(y: dismissOffset)
                // Simultaneous, so the pager still gets the drag. It only acts
                // on a clearly vertical pull.
                .simultaneousGesture(dismissDrag(in: size))

                // The video plays here, in the stack, with no scaleEffect and
                // no offset over it. That is the whole fix for a video that had
                // sound and no picture.
                if current.kind == .video {
                    VideoPage(model: model,
                              item: current,
                              isCurrent: true,
                              onStep: { forward in advance(forward: forward) },
                              onDismiss: { dismiss() })
                        .frame(width: size.width, height: size.height)
                        .ignoresSafeArea()
                        .allowsHitTesting(true)
                        .id(current.id)
                }

                // Zoomed in, this layer takes the touch: a pan moves the
                // picture instead of turning the page underneath it, and the
                // pinch and the double tap that take it back to fit live here
                // too. Not zoomed, the layer does not exist and the pager gets
                // every touch.
                if current.kind == .photo && zoom.isZoomed && !pinching {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(panGesture(in: size))
                        .simultaneousGesture(pinchGesture(in: size))
                        .gesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { _ in
                                    withAnimation(Theme.Motion.settle) { zoom = ZoomState() }
                                }
                        )
                }

                chrome
                    .opacity(chromeVisible ? 1 : 0)
                    .allowsHitTesting(chromeVisible)
            }
            .frame(width: size.width, height: size.height)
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
                pageAspect = nil
                preloadNeighbour()
            }
            .onAppear {
                lastSize = size
                preloadNeighbour()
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
            if phase != .active { decoded.removeAll() }
        }
        .onDisappear { decoded.removeAll() }
        .sheet(item: $shareItem) { payload in
            ShareSheet(items: [payload.url])
        }
        .alert(T.share, isPresented: $shareFailed) {
            Button(T.ok) { shareFailed = false }
        } message: {
            Text(T.shareFailed)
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
    private func pageContent(for item: VaultItem, isCurrent: Bool, in size: CGSize) -> some View {
        if !isCurrent || item.kind == .video {
            // A video's still is a poster in both cases: AVPlayerViewController
            // draws black inside a scaled or offset hierarchy, and a
            // neighbour's soundtrack played off screen.
            if item.kind == .video {
                ThumbPoster(loader: model.thumbnails, item: item)
            } else {
                // A neighbour is decoded at 1600, not at 2400 and not from the
                // 320 thumbnail: a screen this size needs about 1179px, so 1600
                // is sharp, and the step between a neighbour and the page on
                // screen is no longer visible as a pop in the middle of a
                // swipe. Both sizes land in the same cache.
                NeighbourPage(model: model,
                              item: item,
                              cached: decoded[item.id]) { id, image in
                    remember(image, for: id)
                }
            }
        } else {
            PhotoPage(model: model,
                      item: item,
                      isCurrent: true,
                      cachedImage: decoded[item.id]) { id, image, drawn in
                remember(image, for: id)
                guard id == currentID else { return }
                pageAspect = drawn.height > 0 ? drawn.width / drawn.height : nil
            }
            // The zoom belongs to this page, not to the pager: on the container
            // it carried the neighbours along with it.
            .scaleEffect(zoom.scale)
            .offset(x: zoom.offset.width, y: zoom.offset.height)
            // Simultaneous: a pinch and a double tap are not a page turn, and
            // the pager keeps its own drag.
            .simultaneousGesture(pinchGesture(in: size))
            .gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in
                        toggleZoom(at: value.location, in: size)
                    }
            )
            .onTapGesture(count: 1) {
                withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
            }
        }
    }

    /// The page after the one on screen is decoded in the background as soon
    /// as the viewer settles, so the next swipe has nothing to wait for.
    private func preloadNeighbour() {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return }
        let next = index + 1
        guard pages.indices.contains(next) else { return }
        let item = pages[next]
        guard item.kind == .photo, decoded[item.id] == nil else { return }
        let model = self.model
        Task.detached(priority: .utility) {
            guard let data = model.mediaData(for: item.id),
                  let scaled = MediaProbe.downsampledImage(data, maxPixelSize: NeighbourPage.pixelSize) else { return }
            let picture = UIImage(cgImage: scaled)
            await MainActor.run { remember(picture, for: item.id) }
        }
    }

    /// Six full pictures is already a lot to hold; the oldest goes first.
    private func remember(_ image: UIImage, for id: UUID) {
        if decoded.count >= 6, decoded[id] == nil,
           let oldest = decoded.keys.first(where: { $0 != currentID }) {
            decoded.removeValue(forKey: oldest)
        }
        decoded[id] = image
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
                Button {
                    Theme.Haptics.tap()
                    let item = current
                    Task.detached(priority: .userInitiated) {
                        let url = model.shareURL(for: item)
                        await MainActor.run {
                            if let url {
                                shareItem = SharePayload(url: url)
                            } else {
                                shareFailed = true
                            }
                        }
                    }
                } label: {
                    chromeButton(symbol: "square.and.arrow.up")
                }
                .accessibilityLabel(T.share)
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
            .frame(width: 38, height: 38)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .background(Circle().fill(Color.white.opacity(0.10)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
    }

    // MARK: - Gestures

    private func pinchGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinching) { _, state, _ in state = true }
            .onChanged { value in applyPinch(value, in: size) }
            .onEnded { _ in
                pinchBaseline = nil
                settleZoom(in: size)
            }
    }

    /// Swipe down to leave. It is simultaneous with the pager and only acts on
    /// a pull that is clearly vertical, so the two never fight.
    private func dismissDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !zoom.isZoomed, current.kind == .photo else { return }
                let dx = abs(value.translation.width)
                let dy = value.translation.height
                guard dy > 0, dy > dx * 1.5 else { return }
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

    /// Used by the video player's own swipe: the pager cannot turn a page that
    /// is a video, because the player owns the touches over it.
    private func advance(forward: Bool) {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return }
        let next = forward ? index + 1 : index - 1
        guard pages.indices.contains(next) else { return }
        withAnimation(Theme.Motion.settle) { currentID = pages[next].id }
        Theme.Haptics.tap()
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
struct NeighbourPage: View {
    static let pixelSize = 1600

    @ObservedObject var model: AppModel
    let item: VaultItem
    var cached: UIImage?
    let onDecoded: (UUID, UIImage) -> Void

    @State private var image: UIImage?

    private var shown: UIImage? { image ?? cached }

    var body: some View {
        Group {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            guard image == nil, cached == nil else { return }
            let model = self.model
            let id = item.id
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = model.mediaData(for: id),
                      let scaled = MediaProbe.downsampledImage(data, maxPixelSize: NeighbourPage.pixelSize) else { return nil }
                return UIImage(cgImage: scaled)
            }.value
            guard let picture = decoded, !Task.isCancelled else { return }
            image = picture
            onDecoded(item.id, picture)
        }
    }
}

struct PhotoPage: View {
    @ObservedObject var model: AppModel
    let item: VaultItem
    /// Only the page on screen is decoded at full size. The two neighbours in
    /// the strip are drawn from their thumbnail: decoding three 2400px images
    /// for a swipe that may never happen was the biggest spike in the viewer.
    var isCurrent: Bool = true
    /// The full picture, when this session already decoded it. Coming back to
    /// a photo you have already seen should not decrypt it again.
    var cachedImage: UIImage?
    /// The picture and the size it draws at, orientation included. The viewer
    /// keeps the picture for the session and needs the size to know how far the
    /// photo may pan when it is zoomed.
    let onLoaded: (UUID, UIImage, CGSize) -> Void

    @State private var image: UIImage?
    @State private var failed = false

    private var shown: UIImage? { image ?? cachedImage }

    var body: some View {
        Group {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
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
        .task(id: "\(item.id)-\(isCurrent)") {
            guard isCurrent, !failed else { return }
            if image == nil, let cachedImage { image = cachedImage }
            // A neighbour is cached at 1600. The page on screen upgrades itself
            // to 2400 in the background, and the copy in hand stays visible
            // until the sharp one is there.
            let held = image?.size.width ?? 0
            guard held < 2000 else { return }
            let model = self.model
            let id = item.id
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = model.mediaData(for: id),
                      let scaled = MediaProbe.downsampledImage(data, maxPixelSize: 2400) else { return nil }
                return UIImage(cgImage: scaled)
            }.value
            if let picture = decoded {
                withAnimation(Theme.Motion.soft) { image = picture }
                guard !Task.isCancelled else { return }
                onLoaded(item.id, picture, picture.size)
            } else {
                failed = true
            }
        }
    }
}

struct VideoPage: View {
    @ObservedObject var model: AppModel
    let item: VaultItem
    /// The player runs only while this page is the one on screen.
    var isCurrent: Bool = true

    @Environment(\.scenePhase) private var scenePhase
    @State private var url: URL?
    /// A video is decrypted to a file before it plays, and that can fail. The
    /// spinner used to turn for ever with nothing to say.
    @State private var failed = false
    /// Our own transport: the system bar is off.
    @State private var wantsPlayback = true
    @State private var progress: Double = 0
    @State private var exportGeneration = 0
    /// The video reached its end: the transport becomes a replay button.
    @State private var finished = false
    /// Where a drag on the bar has taken it, and the token that makes the
    /// player seek there.
    @State private var seekFraction: Double = 0
    @State private var seekToken = 0
    var onStep: (Bool) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    var body: some View {
        Group {
            if let url {
                ZStack(alignment: .bottom) {
                    VideoPlayerView(url: url,
                                    isCurrent: isCurrent && scenePhase == .active,
                                    wantsPlayback: wantsPlayback,
                                    seekToken: seekToken,
                                    seekFraction: seekFraction,
                                    onProgress: { fraction in
                                        guard !finished else { return }
                                        progress = fraction
                                    },
                                    onEnded: {
                                        finished = true
                                        wantsPlayback = false
                                        progress = 1
                                    })
                    .ignoresSafeArea()

                    HStack(spacing: Theme.Space.s) {
                        Button {
                            if finished {
                                // Play after the end does nothing on its own:
                                // the player is sitting at the last frame.
                                finished = false
                                progress = 0
                                seekFraction = 0
                                seekToken &+= 1
                                wantsPlayback = true
                            } else {
                                wantsPlayback.toggle()
                            }
                        } label: {
                            Image(systemName: finished ? "arrow.counterclockwise"
                                     : wantsPlayback ? "pause.fill" : "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.onViewer)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(finished ? T.replayVideo
                                            : wantsPlayback ? T.pauseVideo : T.playVideo)

                        // A bar you can drag, not a picture of one. Tapping or
                        // dragging it seeks; the player follows through the
                        // seek token.
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(Theme.onViewer)
                                    .frame(width: max(0, bar.size.width * progress))
                            }
                            .frame(height: 4)
                            .frame(maxHeight: .infinity, alignment: .center)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let width = max(1, bar.size.width)
                                        let fraction = min(1, max(0, value.location.x / width))
                                        seekFraction = fraction
                                        progress = fraction
                                        seekToken &+= 1
                                    }
                                    .onEnded { _ in
                                        if finished, seekFraction < 0.98 {
                                            finished = false
                                            wantsPlayback = true
                                        }
                                    }
                            )
                        }
                        .frame(height: 44)
                    }
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.bottom, Theme.Space.m)
                }
                .gesture(
                    DragGesture(minimumDistance: 20).onEnded { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            onStep(value.translation.width < 0)
                        } else if value.translation.height > 140 {
                            onDismiss()
                        }
                    }
                )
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
            guard isCurrent else { return }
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
            // page back to loading so .task exports it again, instead of leaving
            // a player pointing at a file that no longer exists.
            guard let current = url,
                  !FileManager.default.fileExists(atPath: current.path) else { return }
            url = nil
            failed = false
            exportGeneration += 1
        }
        .onAppear {
            // Without this the silent switch mutes the video.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onChange(of: isCurrent) { _, live in
            guard !live else { return }
            // Off screen: the player is dismantled. The decrypted copy stays
            // for the session (the model owns it) so coming back to the same
            // video does not decrypt it a second time.
            url = nil
            failed = false
        }
        .onDisappear {
            wantsPlayback = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
