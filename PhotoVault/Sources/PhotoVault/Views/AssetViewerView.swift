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
    /// What the save button is doing. The viewer is a full screen cover, so the
    /// library's notice bar and alert are both behind it: without this the
    /// button was silent on success and on failure.
    @State private var exportState: ExportState = .idle

    private enum ExportState: Equatable { case idle, working, saved, failed }

    // Zoom and pan belong to the viewer, not to the page: only one page is on
    // screen at a time and the gestures that drive them sit on the container
    // around it, so the transform has to live at that same level.
    @State private var zoom = ZoomState()
    @State private var pageOffset: CGFloat = 0
    /// Bumped by every step, so an older animation cannot finish the move.
    @State private var stepToken = 0
    /// The heart flips with the tap and is put back if the write fails.
    @State private var favoriteOverride: Bool?
    @State private var dismissOffset: CGFloat = 0
    @State private var dragAxis: DragAxis?
    @State private var dragActive = false
    @State private var panAtDragStart: CGSize = .zero
    @State private var pinchBaseline: PinchBaseline?
    /// Set once a pinch moves, so the drag that runs alongside it cannot also
    /// page or dismiss on the same finger travel.
    @State private var pinchMoved = false
    @GestureState private var pinching = false
    /// True while a drag is live. A cancelled drag never calls onEnded.
    @GestureState private var dragLive = false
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
        let live = Set(model.items.map { $0.id })
        let kept = items.filter { live.contains($0.id) }
        if kept.isEmpty { return model.items.isEmpty ? [startItem] : model.items }
        return kept
    }

    private var current: VaultItem {
        model.item(withID: currentID) ?? pages.first(where: { $0.id == currentID }) ?? startItem
    }

    /// The pages on screen: previous at -1, current at 0, next at +1.
    ///
    /// Each page is identified by its photo, not by the slot number it happens
    /// to sit in. That is the difference between a page that slides from one
    /// slot to the other and a page that is thrown away and built again: with
    /// the slot as the identity, every swipe changed the id of the content in
    /// the middle, SwiftUI rebuilt the page from scratch, and the photo decoded
    /// again from nil. That was the flash and the "strange" turn.
    private var visible: [VisiblePage] {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else {
            return [VisiblePage(item: current, slot: 0)]
        }
        var result: [VisiblePage] = []
        if index > 0 { result.append(VisiblePage(item: pages[index - 1], slot: -1)) }
        result.append(VisiblePage(item: pages[index], slot: 0))
        if index + 1 < pages.count { result.append(VisiblePage(item: pages[index + 1], slot: 1)) }
        return result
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

                // Every page is placed by its slot and identified by its photo.
                // The page that moves from slot 1 to slot 0 is the same view the
                // whole way: it slides, it is not rebuilt, and the picture does
                // not decode again.
                ZStack {
                    ForEach(visible) { entry in
                        pageContent(for: entry.item, isCurrent: entry.slot == 0)
                            .frame(width: size.width, height: size.height)
                            // The zoom and the drag-to-dismiss belong to the
                            // page on screen. On the whole strip they carried
                            // the neighbours along with it.
                            .scaleEffect(entry.slot == 0 ? zoom.scale : 1)
                            .offset(x: CGFloat(entry.slot) * size.width + pageOffset
                                        + (entry.slot == 0 ? zoom.offset.width : 0),
                                    y: entry.slot == 0 ? dismissOffset + zoom.offset.height : 0)
                            .id(entry.item.id)
                    }
                }
                .frame(width: size.width, height: size.height)

                // The video plays here, in the stack, with no scaleEffect and
                // no offset over it. That is the whole fix for a video that had
                // sound and no picture.
                if current.kind == .video {
                    VideoPage(model: model,
                              item: current,
                              isCurrent: true,
                              onStep: { forward in step(forward: forward) },
                              onDismiss: { dismiss() })
                        .frame(width: size.width, height: size.height)
                        .ignoresSafeArea()
                        .allowsHitTesting(true)
                        .id(current.id)
                }

                // The gestures get their own layer between the photo and the
                // chrome: on the container they were also competing with the
                // chrome buttons for the same touch.
                // Photos only. Over a video this layer sat on top of the
                // player and swallowed its controls, and the decision is that
                // the player keeps them: a video is closed with the X.
                if current.kind == .photo {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(gestures(in: size))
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
                    // scaled with the backdrop half faded.
                    if lastSize != .zero { settleZoom(in: lastSize) }
                }
            }
            .onChange(of: dragLive) { _, live in
                // onEnded never runs for a cancelled drag, so without this the
                // old axis and a stuck pinchMoved poisoned every drag after it.
                if !live {
                    dragAxis = nil
                    dragActive = false
                    pinchMoved = false
                }
            }
            .onChange(of: currentID) { _, _ in
                favoriteOverride = nil
                zoom = ZoomState()
                dragAxis = nil
                dragActive = false
                pinchBaseline = nil
                pinchMoved = false
                pageAspect = nil
            }
            .onAppear { lastSize = size }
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
    }

    private var backdropOpacity: Double {
        let fade = max(0, min(1, 1 - Double(abs(dismissOffset)) / 400))
        return chromeVisible ? 1 : 0.96 * fade + 0.04
    }

    // MARK: - Page content

    @ViewBuilder
    private func pageContent(for item: VaultItem, isCurrent: Bool) -> some View {
        if !isCurrent || item.kind == .video {
            // A neighbour is never decoded at full size: it is the thumbnail
            // that is already on disk. Decoding 2400px for the page either side
            // is what made a swipe heavy. A video's still is a poster in both
            // cases: AVPlayerViewController draws black inside a scaled or
            // offset hierarchy, and a neighbour's soundtrack played off screen.
            ThumbPoster(loader: model.thumbnails, item: item)
        } else {
            PhotoPage(model: model,
                      item: item,
                      isCurrent: true,
                      cachedImage: decoded[item.id]) { id, image, drawn in
                remember(image, for: id)
                guard id == currentID else { return }
                pageAspect = drawn.height > 0 ? drawn.width / drawn.height : nil
            }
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
                .accessibilityLabel(shownFavorite ? "شيل من المفضلة" : "ضيف للمفضلة")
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
                .accessibilityLabel(exportState == .saved ? "اتحفظت في Photos" : "احفظ في Photos")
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
                    .accessibilityLabel("رجّع الصورة")
                } else {
                Button {
                    confirmDelete = true
                } label: {
                    chromeButton(symbol: "trash")
                }
                .accessibilityLabel("احذف")
                .confirmationDialog("تحذف العنصر ده؟",
                                    isPresented: $confirmDelete,
                                    titleVisibility: .visible) {
                    Button("احذف", role: .destructive) { deleteCurrent() }
                    Button("إلغاء", role: .cancel) {}
                } message: {
                    Text("هيروح لـ«المحذوفة» ويفضل قابل للرجوع ٣٠ يوم.")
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

    private func gestures(in size: CGSize) -> some Gesture {
        let pinch = MagnifyGesture()
            .updating($pinching) { _, state, _ in state = true }
            .onChanged { value in applyPinch(value, in: size) }
            .onEnded { _ in settleZoom(in: size) }

        let drag = DragGesture(minimumDistance: 10)
            .updating($dragLive) { _, state, _ in state = true }
            .onChanged { value in applyDrag(value, in: size) }
            .onEnded { value in finishDrag(value, in: size) }

        let taps = SpatialTapGesture(count: 2)
            .onEnded { value in toggleZoom(at: value.location, in: size) }
            .exclusively(before: TapGesture(count: 1).onEnded {
                // A video has the player's own bar along the bottom, in the
                // place the caption sits. Two bars over each other, both toggled
                // by the same tap, so the chrome stays put for video.
                guard current.kind == .photo else { return }
                withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
            })

        return drag.simultaneously(with: pinch).simultaneously(with: taps)
    }

    /// Pinch keeps the point between the fingers where it is and grows the photo
    /// around it, the way Photos does, instead of always growing from the centre.
    private func applyPinch(_ value: MagnifyGesture.Value, in size: CGSize) {
        guard current.kind == .photo else { return }
        if !pinchMoved {
            // The drag that arrives with the first two fingers had already put
            // the page a little way over and dimmed the backdrop. Take it back
            // before the zoom starts, or the photo settles off-centre.
            pageOffset = 0
            dismissOffset = 0
            pinchMoved = abs(value.magnification - 1) > 0.005
        }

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

    private func applyDrag(_ value: DragGesture.Value, in size: CGSize) {
        // Two fingers are a pinch; the drag they also produce is not a pan.
        guard !pinching else { return }

        if !dragActive {
            dragActive = true
            panAtDragStart = zoom.offset
            pinchMoved = false
            if !zoom.isZoomed {
                // The axis is kept once it is chosen, so a drag cannot flip
                // between paging and dismissing. It is chosen below, as soon as
                // one direction clearly wins: deciding at 10 pt left a diagonal
                // drag with no axis at all, and then nothing happened.
                dragAxis = nil
            }
        }

        if !zoom.isZoomed, dragAxis == nil {
            let dx = abs(value.translation.width)
            let dy = abs(value.translation.height)
            if dx > dy * 1.35 {
                dragAxis = .horizontal
            } else if dy > dx * 1.35 {
                dragAxis = .vertical
            }
        }

        if zoom.isZoomed {
            // Zoomed in, the photo pans in both directions, inside its edges.
            let moved = CGSize(width: panAtDragStart.width + value.translation.width,
                               height: panAtDragStart.height + value.translation.height)
            zoom.offset = clamped(moved, scale: zoom.scale, in: size)
            return
        }

        switch dragAxis {
        case .horizontal:
            pageOffset = value.translation.width
        case .vertical:
            dismissOffset = max(0, value.translation.height)
        case .none:
            break
        }
    }

    private func finishDrag(_ value: DragGesture.Value, in size: CGSize) {
        let axis = dragAxis
        dragAxis = nil
        dragActive = false

        guard !pinching else { return }
        if pinchMoved {
            pinchMoved = false
            withAnimation(Theme.Motion.settle) {
                pageOffset = 0
                dismissOffset = 0
            }
            settleZoom(in: size)
            return
        }

        if zoom.isZoomed {
            settleZoom(in: size)
            return
        }

        switch axis {
        case .horizontal:
            let predicted = value.predictedEndTranslation.width
            let threshold = size.width * 0.22
            if predicted < -threshold {
                step(forward: true)
            } else if predicted > threshold {
                step(forward: false)
            } else {
                withAnimation(Theme.Motion.settle) { pageOffset = 0 }
            }
        case .vertical:
            let pull = max(value.translation.height, value.predictedEndTranslation.height)
            if pull > 160 {
                dismiss()
            } else {
                withAnimation(Theme.Motion.settle) { dismissOffset = 0 }
            }
        case .none:
            withAnimation(Theme.Motion.settle) {
                pageOffset = 0
                dismissOffset = 0
            }
        }
    }

    /// Back inside the photo's edges, and out of zoom altogether when the pinch
    /// ended near 1x.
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

    private func step(forward: Bool) {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return }
        stepToken &+= 1
        let token = stepToken
        let next = forward ? index + 1 : index - 1
        guard pages.indices.contains(next) else {
            withAnimation(Theme.Motion.settle) { pageOffset = 0 }
            return
        }
        // The page that is leaving slides all the way out, then the id changes
        // with the animation off so the new page starts centred. Cutting
        // straight to the next photo was what looked wrong on the phone.
        let width = lastSize.width > 0 ? lastSize.width : 1
        let travel: CGFloat = forward ? -width : width
        withAnimation(Theme.Motion.settle) {
            pageOffset = travel
        } completion: {
            // A second swipe during the slide used to cut to its own page and
            // leave the strip half way out.
            guard token == stepToken else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pageOffset = 0
                currentID = pages[next].id
            }
            Theme.Haptics.tap()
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

private struct VisiblePage: Identifiable {
    let item: VaultItem
    let slot: Int
    var id: UUID { item.id }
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

private enum DragAxis {
    case horizontal
    case vertical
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
            guard isCurrent, image == nil, cachedImage == nil, !failed else { return }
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
    var onStep: (Bool) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    var body: some View {
        Group {
            if let url {
                ZStack(alignment: .bottom) {
                    VideoPlayerView(url: url,
                                    isCurrent: isCurrent && scenePhase == .active,
                                    wantsPlayback: wantsPlayback) { fraction in
                        progress = fraction
                    }
                    .ignoresSafeArea()

                    HStack(spacing: Theme.Space.s) {
                        Button {
                            wantsPlayback.toggle()
                        } label: {
                            Image(systemName: wantsPlayback ? "pause.fill" : "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.onViewer)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(wantsPlayback ? "وقّف الفيديو" : "شغّل الفيديو")

                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(Theme.onViewer)
                                    .frame(width: max(0, bar.size.width * progress))
                            }
                            .frame(height: 4)
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 44)
                        .allowsHitTesting(false)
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
                    Text("بنجهّز الفيديو…")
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
