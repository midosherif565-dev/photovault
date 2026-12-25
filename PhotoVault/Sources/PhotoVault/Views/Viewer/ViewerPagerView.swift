import UIKit
import SwiftUI
import VaultCore

/// The viewer's pager: a horizontally paging `UIScrollView` with a fixed ring of
/// five reused pages.
///
/// Five slots, not three: the page entering the ring then has two full pages of
/// lead time, so a page that is still decoding can never be in front of the user.
///
/// Two rules hold this together.
///
/// The ring is only ever reassigned when the scroll has settled, never during a
/// drag. At that moment the page frames and the `contentOffset` are moved by the
/// same amount inside one runloop, with the screen at rest, so the visible
/// picture does not change and there is no cut. During the drag the ring already
/// holds the pages either side, so nothing has to be rebuilt under the finger.
///
/// The scroll view's own range is exactly the pages that exist: `contentSize` is
/// `min(items.count, slotCount)` pages wide, and the ring is placed so that the
/// first item sits in slot 0 and the last in the last slot. At either end there
/// is physically nowhere to scroll, so the page simply does not move: no empty
/// slot, no black strip, no rubber band, no edge indicator.
final class ViewerPagerView: UIView, UIScrollViewDelegate {

    static let slotCount = 5

    private let scrollView = UIScrollView()
    private var pages: [ViewerPageView] = []
    private var items: [VaultItem] = []
    private(set) var currentIndex = 0
    /// The item index shown in slot 0. Moves so the current page lands in the
    /// slot the range needs it to be in.
    private var base = 0
    /// The slot holding the page on screen.
    private var anchor = 0
    private var box: CGSize = .zero
    private var scale: CGFloat = 3
    private var needsRecentering = true
    private var hasOpened = false
    private var dismissDragActive = false
    private var isShifting = false
    private var scrubActive = false
    private var scrubberFilm: UUID?
    private let scrubber = VideoScrubberView()
    private var lastLayoutSize: CGSize = .zero
    private var dismisser: SwipeDismissController?

    private let model: AppModel

    /// Fires when the settled page changes. Never do image work here.
    var onItemChange: ((UUID) -> Void)?
    /// True while the viewer's chrome is hidden. The host owns the chrome, so
    /// it reports its state back here.
    var isChromeHidden = false

    /// A single tap on a photo page: the viewer toggles its chrome.
    var onPhotoTap: (() -> Void)?
    /// The dismiss drag moved: 0 at rest, 1 at the dismiss threshold.
    var onDismissProgress: ((CGFloat) -> Void)?
    var onDismiss: (() -> Void)?

    private var centerSlot: Int { ViewerPagerView.slotCount / 2 }
    private var visibleSlots: Int { min(items.count, ViewerPagerView.slotCount) }
    private var pageExtent: CGFloat {
        bounds.width > 0 ? CGFloat(visibleSlots) * bounds.width : 0
    }
    private var restOffset: CGFloat {
        bounds.width > 0 ? CGFloat(anchor) * bounds.width : 0
    }

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .black

        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.isPagingEnabled = true
        // A rubber band at an end would reveal the space beyond the last page.
        scrollView.bounces = false
        scrollView.decelerationRate = .fast
        scrollView.alwaysBounceHorizontal = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .black
        scrollView.delaysContentTouches = false
        scrollView.delegate = self
        addSubview(scrollView)

        for _ in 0..<ViewerPagerView.slotCount {
            let page = ViewerPageView(model: model)
            page.isHidden = true
            page.onZoomStateChanged = { [weak self] _, _ in
                self?.updatePagingEnabled()
            }
            page.onSingleTap = { [weak self] page in
                self?.handleTap(on: page)
            }
            // A film that cannot open takes its scrubber with it: a live track
            // under a dead film is a lie.
            page.onVideoFailed = { [weak self] page in
                // Only the page on screen owns the scrubber; a hidden slot
                // failing must not take it from the film he is watching.
                guard let self, !page.isHidden else { return }
                self.scrubber.detach()
                self.scrubber.isHidden = true
            }
            scrollView.addSubview(page)
            pages.append(page)
        }

        // Above the scroll view, not inside a page: a touch on the track can
        // never reach the pager's pan, so a drag there cannot turn the page.
        scrubber.isHidden = true
        scrubber.onScrubStateChanged = { [weak self] active in
            guard let self else { return }
            self.scrubActive = active
            self.updatePagingEnabled()
        }
        addSubview(scrubber)

        installDismisser()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Content

    func setItems(_ newItems: [VaultItem], startAt index: Int) {
        SharedVideoPlayer.shared.pause()
        items = newItems
        currentIndex = newItems.isEmpty ? 0 : min(max(0, index), newItems.count - 1)
        recomputeSlots()
        needsRecentering = true
        setNeedsLayout()
        layoutIfNeeded()
        applyWindow()
        reportCurrentItem()
    }

    var currentItem: VaultItem? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }

    var isCurrentPageZoomedIn: Bool {
        pages.first(where: { $0.pageIndex == currentIndex })?.isZoomedIn ?? false
    }

    func page(at index: Int) -> ViewerPageView? {
        pages.first(where: { $0.pageIndex == index })
    }

    /// The pager's own pan, so the dismiss gesture can recognise alongside it.
    var scrollViewPanGesture: UIPanGestureRecognizer { scrollView.panGestureRecognizer }

    /// The dismiss drag owns the screen while it runs.
    func setDismissDragActive(_ active: Bool) {
        dismissDragActive = active
        updatePagingEnabled()
        guard !active, bounds.width > 0 else { return }
        // The pull may have left the offset a little off its page.
        let rest = CGPoint(x: restOffset, y: 0)
        if scrollView.contentOffset != rest { scrollView.contentOffset = rest }
    }

    /// Viewer closed: cancel everything and release the player and the pictures.
    func tearDown() {
        SharedVideoPlayer.shared.pause()
        scrubber.detach()
        for page in pages { page.leaveWindow() }
        ViewerImageStore.shared.clear()
        ViewerPosterStore.shared.clear()
        SharedVideoPlayer.shared.recycle()
        VideoAudio.deactivate()
    }

    // MARK: - Slots

    /// Where the ring sits for the current page: the first item in slot 0 at the
    /// start of the library, the last in the last slot at the end, the current
    /// page in the middle everywhere else.
    private func recomputeSlots() {
        let visible = visibleSlots
        guard visible > 0 else {
            base = 0
            anchor = 0
            return
        }
        base = min(max(currentIndex - centerSlot, 0), max(0, items.count - visible))
        anchor = min(max(currentIndex - base, 0), visible - 1)
    }

    private func layoutPages() {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.frame = bounds
        for (slot, page) in pages.enumerated() {
            page.frame = CGRect(x: CGFloat(slot) * bounds.width,
                                y: 0,
                                width: bounds.width,
                                height: bounds.height)
        }
        scrollView.contentSize = CGSize(width: pageExtent, height: bounds.height)
        CATransaction.commit()
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let displayScale = window?.screen.scale
            ?? (traitCollection.displayScale > 0 ? traitCollection.displayScale : 3)
        let newBox = CGSize(width: (bounds.width * displayScale).rounded(),
                            height: (bounds.height * displayScale).rounded())
        var changed = false
        if newBox != box {
            box = newBox
            scale = displayScale
            needsRecentering = true
            changed = true
        }
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            needsRecentering = true
            changed = true
        }

        let safeBottom = safeAreaInsets.bottom
        scrubber.frame = CGRect(x: 0,
                                y: bounds.height - safeBottom - 58,
                                width: bounds.width,
                                height: 44)

        recomputeSlots()
        layoutPages()
        if needsRecentering {
            scrollView.contentOffset = CGPoint(x: restOffset, y: 0)
            needsRecentering = false
        }

        if changed {
            for page in pages where page.pageIndex >= 0 { page.resetZoom() }
            applyWindow()
        }

        if !hasOpened {
            hasOpened = true
            // The viewer arrives with a spring instead of a cut: the same
            // response and damping the gallery research gives for the open.
            transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            alpha = 0
            UIView.animate(withDuration: 0.28,
                           delay: 0,
                           usingSpringWithDamping: 0.86,
                           initialSpringVelocity: 0,
                           options: [.curveEaseOut]) {
                self.transform = .identity
                self.alpha = 1
            }
        }
    }

    // MARK: - Scrolling

    /// Nothing here moves the ring. The ring already holds the pages either
    /// side, and shifting it mid-drag is what used to cut. The only thing this
    /// does is hold the offset inside the range if a layout change left it
    /// stale for a frame.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isShifting else { return }
        isShifting = true
        defer { isShifting = false }

        let width = bounds.width
        guard width > 0, !items.isEmpty else { return }

        if dismissDragActive {
            if scrollView.contentOffset.x != restOffset {
                scrollView.contentOffset = CGPoint(x: restOffset, y: 0)
            }
            return
        }

        let maximum = max(0, pageExtent - width)
        let x = scrollView.contentOffset.x
        if x < 0 || x > maximum {
            scrollView.contentOffset = CGPoint(x: min(max(0, x), maximum), y: 0)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // A release exactly on a page boundary does not decelerate, and then
        // there is no didEndDecelerating to settle on.
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settle() }

    /// The scroll has stopped. This is the one place the ring and the offset
    /// move, together, with nothing moving on screen.
    private func settle() {
        guard !isShifting else { return }
        isShifting = true
        defer { isShifting = false }

        let width = bounds.width
        let visible = visibleSlots
        guard width > 0, visible > 0 else { return }

        let slot = min(max(Int((scrollView.contentOffset.x / width).rounded()), 0), visible - 1)
        let index = min(max(base + slot, 0), items.count - 1)

        let changed = index != currentIndex
        currentIndex = index
        recomputeSlots()
        layoutPages()
        if changed {
            // Leaving a film: its sound stops here, before the incoming page is
            // drawn, and not later when the surface happens to be detached.
            SharedVideoPlayer.shared.pause()
            applyWindow()
            reportCurrentItem()
            updateScrubber()
            // One tick per settled page, on a photo only: a film has its own
            // sound and does not need one.
            if currentItem?.kind == .photo { Theme.Haptics.selection() }
        }
        // Content and offset move by the same amount, in this call, at rest.
        let rest = CGPoint(x: restOffset, y: 0)
        if scrollView.contentOffset != rest { scrollView.contentOffset = rest }
    }

    // MARK: - Window

    /// The current page first, then outwards, so the page on screen is the first
    /// thing decoded when the viewer opens.
    private var slotOrder: [Int] {
        var order = [anchor]
        for distance in 1...(ViewerPagerView.slotCount / 2) {
            order.append(anchor + distance)
            order.append(anchor - distance)
        }
        return order.filter { pages.indices.contains($0) }
    }

    /// Idempotent: a page ignores a show for the item and box it already holds.
    private func applyWindow() {
        guard !items.isEmpty, box.width > 0 else { return }

        for slot in slotOrder {
            let index = base + slot
            let page = pages[slot]
            if items.indices.contains(index) {
                page.show(item: items[index], index: index, box: box, scale: scale)
            } else {
                page.showBlank()
            }
        }
        if pages.indices.contains(anchor) {
            pages[anchor].makeCurrent()
        }
        // Recomputed from scratch on every window change, so a page that was
        // recycled while zoomed can never leave paging switched off.
        updatePagingEnabled()
        updateScrubber()
    }

    private func reportCurrentItem() {
        guard let item = currentItem else { return }
        onItemChange?(item.id)
    }

    /// The transport belongs to a film. On a photo there is no strip at all.
    private func updateScrubber() {
        guard let item = currentItem, item.kind == .video else {
            scrubberFilm = nil
            scrubber.detach()
            // A drag that was live on the film before this one must not leave
            // paging switched off on a photo: the grid would sit frozen with
            // nothing to explain it.
            if scrubActive {
                scrubActive = false
                updatePagingEnabled()
            }
            return
        }
        let newFilm = scrubberFilm != item.id
        scrubberFilm = item.id
        scrubber.attach()
        if newFilm { scrubber.reset() }
        scrubber.reveal()
        scrubber.setDuration(VideoDurationStore.shared.cached(item.id))
        VideoDurationStore.shared.duration(for: item) { [weak self] seconds in
            guard let self, self.currentItem?.id == item.id else { return }
            self.scrubber.setDuration(seconds)
        }
    }

    private func updatePagingEnabled() {
        // Only zoom switches paging off. The dismiss drag keeps the scroll view
        // live and pins its offset instead, so a cancelled pull cannot leave the
        // viewer between two pages.
        scrollView.isScrollEnabled = !isCurrentPageZoomedIn && !scrubActive
    }

    // MARK: - Taps

    private func handleTap(on page: ViewerPageView) {
        guard page.pageIndex >= 0 else { return }
        switch page.kind {
        case .video:
            // A film's single tap is shared with the chrome: if the chrome is
            // hidden, the first tap brings it back, and only the next one plays
            // or pauses. Otherwise a film with the chrome hidden could never
            // get its close button back.
            if isChromeHidden {
                onPhotoTap?()
                return
            }
            let playing = SharedVideoPlayer.shared.toggle()
            page.flashIndicator(nowPlaying: playing)
            scrubber.reveal()
            Theme.Haptics.tap()
        case .photo:
            onPhotoTap?()
        }
    }

    // MARK: - Dismiss

    private func installDismisser() {
        let controller = SwipeDismissController(host: self)
        controller.isZoomedIn = { [weak self] in self?.isCurrentPageZoomedIn ?? false }
        controller.pagerPan = { [weak self] in self?.scrollViewPanGesture }
        controller.onDragStateChanged = { [weak self] active in self?.setDismissDragActive(active) }
        controller.onProgress = { [weak self] progress in self?.onDismissProgress?(progress) }
        controller.onDismiss = { [weak self] in self?.onDismiss?() }
        dismisser = controller
    }
}

// MARK: - SwiftUI host

/// Hosts the pager in the SwiftUI viewer. The pager itself is UIKit because
/// SwiftUI's page style cannot recycle pages or say when one entered the window.
struct ViewerPager: UIViewRepresentable {

    let model: AppModel
    let items: [VaultItem]
    let startID: UUID
    var onItemChange: (UUID) -> Void
    var onPhotoTap: () -> Void
    var onDismissProgress: (CGFloat) -> Void
    var onDismiss: () -> Void

    func makeUIView(context: Context) -> ViewerPagerView {
        // Set before the first page asks for a picture: the decode runs on
        // another queue and would otherwise find no provider.
        ViewerImageStore.shared.provider = { [weak model = self.model] id in
            model?.mediaData(for: id)
        }
        let pager = ViewerPagerView(model: model)
        pager.onItemChange = { id in onItemChange(id) }
        pager.onPhotoTap = { onPhotoTap() }
        pager.onDismissProgress = { progress in onDismissProgress(progress) }
        pager.onDismiss = { onDismiss() }
        pager.setItems(items, startAt: items.firstIndex(where: { $0.id == startID }) ?? 0)
        context.coordinator.identifiers = items.map { $0.id }
        return pager
    }

    func updateUIView(_ uiView: ViewerPagerView, context: Context) {
        // Only re-seed when the list really changed: every SwiftUI redraw would
        // otherwise rebuild the window and re-request five pictures.
        let ids = items.map { $0.id }
        guard ids != context.coordinator.identifiers else { return }
        context.coordinator.identifiers = ids
        uiView.setItems(items, startAt: items.firstIndex(where: { $0.id == startID }) ?? 0)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var identifiers: [UUID] = []
    }

    static func dismantleUIView(_ uiView: ViewerPagerView, coordinator: Coordinator) {
        uiView.tearDown()
    }
}
