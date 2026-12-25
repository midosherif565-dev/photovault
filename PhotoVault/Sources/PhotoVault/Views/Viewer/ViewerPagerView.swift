import UIKit
import SwiftUI
import VaultCore

/// The viewer's pager: a horizontally paging `UIScrollView` with a fixed ring of
/// five reused pages.
///
/// Five slots, not three: the page entering the ring then has two full pages of
/// lead time, so a page that is still decoding can never be in front of the user.
///
/// The rule that makes paging look continuous: when the nearest page changes,
/// the ring contents and `contentOffset` move by the same amount inside the same
/// runloop. Apart by one frame and the screen presents new content at the old
/// offset, which is the visible cut.
final class ViewerPagerView: UIView, UIScrollViewDelegate {

    static let slotCount = 5

    private let scrollView = UIScrollView()
    private var pages: [ViewerPageView] = []
    private var items: [VaultItem] = []
    private(set) var currentIndex = 0
    private var box: CGSize = .zero
    private var scale: CGFloat = 3
    private var needsRecentering = true
    private var dismissDragActive = false
    private var isShifting = false
    private var lastLayoutSize: CGSize = .zero
    private var dismisser: SwipeDismissController?

    private let model: AppModel

    /// Fires when the settled page changes. Never do image work here.
    var onItemChange: ((UUID) -> Void)?
    /// A single tap on a photo page: the viewer toggles its chrome.
    var onPhotoTap: (() -> Void)?
    /// The dismiss drag moved: 0 at rest, 1 at the dismiss threshold.
    var onDismissProgress: ((CGFloat) -> Void)?
    var onDismiss: (() -> Void)?

    private var centerSlot: Int { ViewerPagerView.slotCount / 2 }

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .black

        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.isPagingEnabled = true
        // Rubber-banding at the ends would show an empty slot.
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
            scrollView.addSubview(page)
            pages.append(page)
        }

        installDismisser()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Content

    func setItems(_ newItems: [VaultItem], startAt index: Int) {
        items = newItems
        currentIndex = newItems.isEmpty ? 0 : min(max(0, index), newItems.count - 1)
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
        let centre = CGPoint(x: bounds.width * CGFloat(centerSlot), y: 0)
        if scrollView.contentOffset != centre { scrollView.contentOffset = centre }
    }

    /// Viewer closed: cancel everything and release the player and the pictures.
    func tearDown() {
        for page in pages { page.leaveWindow() }
        ViewerImageStore.shared.clear()
        ViewerPosterStore.shared.clear()
        SharedVideoPlayer.shared.recycle()
        VideoAudio.deactivate()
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
            changed = true
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.frame = bounds
        for (slot, page) in pages.enumerated() {
            page.frame = CGRect(x: CGFloat(slot) * bounds.width,
                                y: 0,
                                width: bounds.width,
                                height: bounds.height)
        }
        scrollView.contentSize = CGSize(width: bounds.width * CGFloat(ViewerPagerView.slotCount),
                                        height: bounds.height)
        if needsRecentering {
            scrollView.contentOffset = CGPoint(x: bounds.width * CGFloat(centerSlot), y: 0)
            needsRecentering = false
        }
        CATransaction.commit()

        if changed {
            for page in pages where page.pageIndex >= 0 { page.resetZoom() }
            applyWindow()
        }
    }

    // MARK: - Scrolling

    /// Integer arithmetic and nothing else: no decode, no layout, no view work.
    ///
    /// Writing `contentOffset` calls this delegate again, synchronously, before
    /// the ring has been updated, and a shift of two or more pages always lands
    /// on an exact half page on the way. Without the guard the two calls hand
    /// the shift back and forth for ever.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isShifting else { return }
        let width = scrollView.bounds.width
        guard width > 0, !items.isEmpty else { return }

        isShifting = true
        defer { isShifting = false }

        let centre = width * CGFloat(centerSlot)

        // The swipe-down owns the screen while it runs: the pager stays on its
        // page instead of being switched off and stranded between two.
        if dismissDragActive {
            if scrollView.contentOffset.x != centre {
                scrollView.contentOffset = CGPoint(x: centre, y: 0)
            }
            return
        }

        // The first and the last item have nothing beyond them, so the offset is
        // held at the centre instead of letting an empty slot slide in.
        if (currentIndex == 0 && scrollView.contentOffset.x < centre)
            || (currentIndex == items.count - 1 && scrollView.contentOffset.x > centre) {
            scrollView.contentOffset = CGPoint(x: centre, y: 0)
            return
        }

        let raw = (scrollView.contentOffset.x - centre) / width
        let steps = Int(raw.rounded())
        guard steps != 0 else { return }
        shiftWindow(by: steps, width: width)
    }

    private func shiftWindow(by steps: Int, width: CGFloat) {
        // Clamp the destination first, then move the offset by the number of
        // pages actually taken: a shift of two at the last page used to move the
        // offset twice and the ring once, and every later swipe was a page out.
        let target = min(max(currentIndex + steps, 0), items.count - 1)
        let applied = target - currentIndex
        guard applied != 0 else {
            scrollView.contentOffset = CGPoint(x: width * CGFloat(centerSlot), y: 0)
            return
        }

        currentIndex = target
        // The offset moves with the ring, so the pixels under the finger never
        // change.
        scrollView.contentOffset.x -= CGFloat(applied) * width
        applyWindow()
        reportCurrentItem()
    }

    // MARK: - Window

    /// The centre page first, then outwards, so the page on screen is the first
    /// thing decoded when the viewer opens.
    private var slotOrder: [Int] {
        let center = centerSlot
        var order = [center]
        for distance in 1...(ViewerPagerView.slotCount / 2) {
            order.append(center + distance)
            order.append(center - distance)
        }
        return order.filter { pages.indices.contains($0) }
    }

    /// Idempotent: a page ignores a show for the item and box it already holds.
    private func applyWindow() {
        guard !items.isEmpty, box.width > 0 else { return }

        for slot in slotOrder {
            let index = currentIndex - centerSlot + slot
            let page = pages[slot]
            if items.indices.contains(index) {
                page.show(item: items[index], index: index, box: box, scale: scale)
            } else {
                page.showBlank()
            }
        }
        pages[centerSlot].makeCurrent()
        // Recomputed from scratch on every window shift, so a page that was
        // recycled while zoomed can never leave paging switched off.
        updatePagingEnabled()
    }

    private func reportCurrentItem() {
        guard let item = currentItem else { return }
        onItemChange?(item.id)
    }

    private func updatePagingEnabled() {
        // Only zoom switches paging off. The dismiss drag keeps the scroll view
        // live and pins its offset instead, so a cancelled pull cannot leave the
        // viewer between two pages.
        scrollView.isScrollEnabled = !isCurrentPageZoomedIn
    }

    // MARK: - Taps

    private func handleTap(on page: ViewerPageView) {
        guard page.pageIndex >= 0 else { return }
        switch page.kind {
        case .video:
            // No double tap exists on a film, so this fires with no delay.
            let playing = SharedVideoPlayer.shared.toggle()
            page.flashIndicator(nowPlaying: playing)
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
