import UIKit
import AVFoundation
import VaultCore

/// One page of the viewer. It can host a photo, a zooming scroll view around
/// that photo, or the app's single video surface.
///
/// The page owns its zoom and its own loading; the pager owns the frames and
/// when a page enters or leaves the window. Nothing here runs during a drag:
/// the pager calls `show`, `makeCurrent` and `leaveWindow` at the moments the
/// window changes, and never from a scroll callback.
protocol ViewerPage: AnyObject {
    var pageIndex: Int { get }
    var isZoomedIn: Bool { get }
    func show(item: VaultItem, index: Int, box: CGSize, scale: CGFloat)
    func makeCurrent()
    func leaveWindow()
    func showBlank()
}

final class ViewerPageView: UIView, ViewerPage {

    // MARK: - Tunables

    static let maximumZoom: CGFloat = 4
    private static let doubleTapZoomFloor: CGFloat = 2
    private static let zoomEpsilon: CGFloat = 0.01
    /// Below this the screen-size decode is still sharp enough.
    private static let highResolutionFloor: CGFloat = 1.2

    // MARK: - Views

    private let zoomScroll = UIScrollView()
    private let zoomView = UIView()
    private let imageView = UIImageView()
    private let posterView = UIImageView()
    private let failureLabel = UILabel()
    /// Says what a double tap just did: minus ten or plus ten.
    private let seekBadge = UILabel()
    /// Shown on the last frame instead of a frozen picture with no way on.
    private let replayButton = UIButton(type: .system)
    private let indicator = UIImageView()
    private let surface = SharedVideoPlayer.shared.surface

    // MARK: - State

    private(set) var pageIndex: Int = -1
    private(set) var kind: VaultMediaKind = .photo
    private var item: VaultItem?
    private var box: CGSize = .zero
    /// Bumped on every configure and every recycle: a decode that lands late
    /// cannot paint a page that now shows something else.
    private var generation = 0
    private var lastReportedZoomed = false
    private var highResolutionRequested = false
    private var posterRequested = false
    private var hideIndicator: DispatchWorkItem?
    private var zoomRequestWork: DispatchWorkItem?
    private var installedKind: VaultMediaKind?
    private var singleTap: UITapGestureRecognizer?
    private var doubleTap: UITapGestureRecognizer?
    private weak var model: AppModel?

    /// The page became zoomed in, or came back to fit. The pager stops paging
    /// while the current page is zoomed.
    var onZoomStateChanged: ((ViewerPageView, Bool) -> Void)?
    /// The film on this page could not be opened at all.
    var onVideoFailed: ((ViewerPageView) -> Void)?
    /// A single tap on a photo page. Video play/pause is handled by the pager.
    var onSingleTap: ((ViewerPageView) -> Void)?

    var isZoomedIn: Bool {
        kind == .photo && zoomScroll.zoomScale > zoomScroll.minimumZoomScale + ViewerPageView.zoomEpsilon
    }

    // MARK: - Lifecycle

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true

        zoomScroll.frame = bounds
        zoomScroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        zoomScroll.delegate = self
        zoomScroll.minimumZoomScale = 1
        zoomScroll.maximumZoomScale = ViewerPageView.maximumZoom
        zoomScroll.bouncesZoom = true
        zoomScroll.bounces = false
        zoomScroll.showsVerticalScrollIndicator = false
        zoomScroll.showsHorizontalScrollIndicator = false
        // Safe-area insets would shift the fit rect and the zoom maths.
        zoomScroll.contentInsetAdjustmentBehavior = .never
        zoomScroll.delaysContentTouches = false
        addSubview(zoomScroll)

        // The one view the zoom scales. It always fills the scroll view, so the
        // letterbox lives inside the zoomed content, exactly like Photos.
        zoomView.frame = zoomScroll.bounds
        zoomView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        zoomScroll.addSubview(zoomView)

        imageView.frame = zoomView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        zoomView.addSubview(imageView)

        posterView.frame = zoomView.bounds
        posterView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        posterView.contentMode = .scaleAspectFit
        posterView.backgroundColor = .black
        posterView.isHidden = true
        zoomView.addSubview(posterView)

        failureLabel.text = T.couldNotOpen
        failureLabel.font = .systemFont(ofSize: 15, weight: .regular)
        failureLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        failureLabel.textAlignment = .center
        failureLabel.numberOfLines = 0
        failureLabel.isHidden = true
        failureLabel.isUserInteractionEnabled = false
        failureLabel.isAccessibilityElement = true
        zoomView.addSubview(failureLabel)

        indicator.contentMode = .scaleAspectFit
        indicator.tintColor = .white
        indicator.alpha = 0
        indicator.isUserInteractionEnabled = false
        indicator.isAccessibilityElement = true
        indicator.accessibilityLabel = T.preparingVideo
        addSubview(indicator)

        seekBadge.font = .systemFont(ofSize: 13, weight: .semibold)
        seekBadge.textColor = .white
        seekBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        seekBadge.textAlignment = .center
        seekBadge.layer.cornerRadius = 12
        seekBadge.layer.masksToBounds = true
        seekBadge.alpha = 0
        seekBadge.isUserInteractionEnabled = false
        addSubview(seekBadge)

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "arrow.counterclockwise")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 34, weight: .light)
        config.baseForegroundColor = .white
        replayButton.configuration = config
        replayButton.isHidden = true
        replayButton.accessibilityLabel = T.replayLabel
        replayButton.addTarget(self, action: #selector(replayTapped), for: .touchUpInside)
        addSubview(replayButton)
    }

    @objc private func replayTapped() {
        Theme.Haptics.press()
        replayButton.isHidden = true
        guard let item = SharedVideoPlayer.shared.player.currentItem else { return }
        // Loop stays off: this is a deliberate second run, not a repeat.
        item.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            SharedVideoPlayer.shared.player.play()
        }
    }

    /// The badge that pairs with the haptic, so the eye and the hand get the
    /// same answer at the same time.
    private func flashSeekBadge(_ text: String) {
        seekBadge.text = "  \(text)  "
        seekBadge.sizeToFit()
        seekBadge.frame.size.width += 10
        seekBadge.frame.size.height = 24
        seekBadge.center = CGPoint(x: bounds.midX, y: bounds.midY - 70)
        seekBadge.alpha = 1
        UIView.animate(withDuration: 0.45, delay: 0.35, options: [.curveEaseOut]) { [weak self] in
            self?.seekBadge.alpha = 0
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        zoomScroll.frame = bounds
        let side: CGFloat = 56
        indicator.frame = CGRect(x: bounds.midX - side / 2,
                                 y: bounds.midY - side / 2,
                                 width: side,
                                 height: side)
        replayButton.frame = CGRect(x: bounds.midX - 34, y: bounds.midY - 34, width: 68, height: 68)
        let labelSize = failureLabel.sizeThatFits(CGSize(width: max(0, bounds.width - 64),
                                                         height: bounds.height))
        failureLabel.frame = CGRect(x: bounds.midX - labelSize.width / 2,
                                    y: bounds.midY - labelSize.height / 2,
                                    width: labelSize.width,
                                    height: labelSize.height)
    }

    // MARK: - Pager lifecycle

    func show(item: VaultItem, index: Int, box: CGSize, scale: CGFloat) {
        // Idempotent: the pager calls this for every slot on every window shift.
        if let held = self.item, held.id == item.id, self.box == box {
            pageIndex = index
            return
        }

        generation += 1
        isHidden = false
        // Zoom first, then content: a frame or an image set while zoomed jumps.
        // Skipped when the page is at fit, so a neighbour's show() costs nothing.
        if isZoomedIn { resetZoom() }
        // This page is being handed a different asset: if the film surface is
        // on it, it belongs to the asset that is leaving.
        detachSurface()
        self.item = item
        self.box = box
        pageIndex = index
        kind = item.kind
        // A photo after a broken film kept the film's sentence on screen.
        failureLabel.text = T.couldNotOpen
        failureLabel.isHidden = true
        indicator.alpha = 0
        highResolutionRequested = false
        posterRequested = false
        zoomScroll.isScrollEnabled = (kind == .photo)
        zoomScroll.minimumZoomScale = 1
        zoomScroll.maximumZoomScale = kind == .photo ? ViewerPageView.maximumZoom : 1

        switch kind {
        case .photo:
            posterView.image = nil
            posterView.isHidden = true
            imageView.isHidden = false
            showPhoto(item: item, box: box)
        case .video:
            imageView.image = nil
            imageView.isHidden = true
            showVideo(item: item, box: box)
        }
        reportZoomState()
    }

    func makeCurrent() {
        // The taps are installed here, on the page the user is actually on, not
        // on all five inside the scroll callback.
        installTapRecognizers(for: kind)
        guard kind == .video, let item else { return }
        // A neighbour only carries the poster the vault stored at import. The
        // film's own first frame is generated at full size for the page the
        // user is on, and only for it: a decrypt per neighbour is disk work
        // nobody asked for.
        loadPoster(item: item, box: box)
        // Already showing this page's film.
        guard surface.superview !== self else { return }
        attachSurfaceAndPlay()
    }

    func leaveWindow() {
        generation += 1
        if let item {
            ViewerImageStore.shared.cancel(item: item, box: box)
            ViewerPosterStore.shared.cancel(item: item, box: box)
        }
        zoomRequestWork?.cancel()
        zoomRequestWork = nil
        hideIndicator?.cancel()
        hideIndicator = nil
        detachSurface()
        resetZoom()
        imageView.image = nil
        posterView.image = nil
        posterView.isHidden = true
        failureLabel.text = T.couldNotOpen
        failureLabel.isHidden = true
        indicator.alpha = 0
        imageView.isAccessibilityElement = false
        posterView.isAccessibilityElement = false
        item = nil
        pageIndex = -1
        installedKind = nil
        highResolutionRequested = false
        transform = .identity
        alpha = 1
        isHidden = true
    }

    func showBlank() { leaveWindow() }

    // MARK: - Content

    private func showPhoto(item: VaultItem, box: CGSize) {
        accessibilityLabel = item.originalFilename
        // The picture was silent: the page announced a filename and nothing
        // described the image underneath it.
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = T.photoPageLabel
        posterView.isAccessibilityElement = false
        if let decoded = ViewerImageStore.shared.cachedImage(for: item, box: box) {
            imageView.image = decoded
            return
        }
        // The grid thumbnail is already decoded: a page is never black.
        imageView.image = model?.thumbnails.cached(item.id)
        loadPhoto(item: item, box: box)
    }

    private func loadPhoto(item: VaultItem, box: CGSize) {
        let token = generation
        let id = item.id
        ViewerImageStore.shared.load(item: item, box: box) { [weak self] image in
            guard let self, self.generation == token, self.item?.id == id else { return }
            guard let image else {
                if self.imageView.image == nil { self.failureLabel.isHidden = false }
                return
            }
            self.failureLabel.isHidden = true
            self.imageView.image = image
        }
    }

    private func showVideo(item: VaultItem, box: CGSize) {
        accessibilityLabel = T.videoPageLabel
        posterView.isAccessibilityElement = true
        posterView.accessibilityLabel = T.videoPageLabel
        imageView.isAccessibilityElement = false
        // A page that comes back for another film must not still offer the
        // replay arrow of the one before it.
        replayButton.isHidden = true
        failureLabel.isHidden = true
        posterView.isHidden = false
        if let poster = ViewerPosterStore.shared.cachedPoster(for: item, box: box) {
            posterView.image = poster
        } else {
            posterView.image = model?.thumbnails.cached(item.id)
        }
    }

    private func loadPoster(item: VaultItem, box: CGSize) {
        guard let model, !posterRequested else { return }
        posterRequested = true
        let token = generation
        let id = item.id
        ViewerPosterStore.shared.poster(item: item, box: box, url: { [weak model] in
            model?.playbackURL(for: item)
        }, completion: { [weak self] image in
            guard let self, self.generation == token, self.item?.id == id, let image else { return }
            self.posterView.image = image
        })
    }

    // MARK: - Video surface

    private func attachSurfaceAndPlay() {
        guard let item, let model, item.kind == .video else { return }
        let token = generation
        let id = item.id
        // Decrypting the film to a file is disk I/O, so it never runs on main.
        // Chunked files stream through the range reader; a version 1 file has
        // to be decrypted to a temporary file first, exactly as before.
        let asset = model.streamingAsset(for: item)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let url = asset == nil ? model.playbackURL(for: item) : nil
            DispatchQueue.main.async {
                guard let self, self.generation == token, self.item?.id == id else { return }
                if let asset {
                    self.attachSurface()
                    SharedVideoPlayer.shared.play(asset: asset, itemID: id)
                } else if let url {
                    self.attachSurface()
                    SharedVideoPlayer.shared.play(url: url, itemID: id)
                } else {
                    // The bytes would not decrypt or the file is gone: say so
                    // instead of leaving a poster that looks like a paused film.
                    self.failureLabel.text = T.videoFailed
                    self.failureLabel.isHidden = false
                    self.surface.alpha = 0
                    self.onVideoFailed?(self)
                }
            }
        }
    }

    private func attachSurface() {
        if surface.superview !== self {
            surface.removeFromSuperview()
            surface.frame = bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface.alpha = 0
            insertSubview(surface, aboveSubview: zoomScroll)
            // The readiness signal is edge-triggered: a layer that is already
            // ready would never send it again.
            if surface.playerLayer.isReadyForDisplay { surface.alpha = 1 }
        }
        // The poster stays underneath until a frame is really on screen.
        SharedVideoPlayer.shared.onFirstFrameVisible = { [weak self] in
            guard let self, self.surface.superview === self else { return }
            self.failureLabel.isHidden = true
            UIView.animate(withDuration: 0.12) { self.surface.alpha = 1 }
        }
        SharedVideoPlayer.shared.onEnded = { [weak self] in
            guard let self, self.surface.superview === self else { return }
            self.replayButton.isHidden = false
        }
        // A film that cannot be played says so, instead of sitting on its
        // poster looking like a picture that will not move.
        SharedVideoPlayer.shared.onFailed = { [weak self] in
            guard let self, self.surface.superview === self else { return }
            self.failureLabel.text = T.videoFailed
            self.failureLabel.isHidden = false
            self.surface.alpha = 0
        }
    }

    private func detachSurface() {
        // Only the page the surface is actually on may release it: another
        // page's show() must not clear the fade that is waiting for its first
        // frame.
        guard surface.superview === self else { return }
        SharedVideoPlayer.shared.recycle()
    }

    // MARK: - Indicator

    /// The glyph says what the next tap will do, then gets out of the way.
    func flashIndicator(nowPlaying: Bool) {
        hideIndicator?.cancel()
        indicator.image = UIImage(systemName: nowPlaying ? "pause.fill" : "play.fill")
        indicator.alpha = 1
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.indicator.alpha = 0 }
        }
        hideIndicator = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    // MARK: - Taps

    private func installTapRecognizers(for kind: VaultMediaKind) {
        guard installedKind != kind else { return }
        installedKind = kind
        if let singleTap { removeGestureRecognizer(singleTap) }
        if let doubleTap { removeGestureRecognizer(doubleTap) }
        singleTap = nil
        doubleTap = nil

        let single = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        single.numberOfTapsRequired = 1
        addGestureRecognizer(single)
        singleTap = single

        // Both kinds take a double tap: zoom on a photo, ten seconds either
        // way on a film. The single tap waits for the double to fail, which is
        // the price of having both.
        let double = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        single.require(toFail: double)
        doubleTap = double
    }

    @objc private func handleSingleTap() {
        onSingleTap?(self)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if kind == .video {
            // Left half goes back, right half goes forward, ten seconds each.
            let point = gesture.location(in: self)
            let forward = point.x >= bounds.midX
            guard SharedVideoPlayer.shared.seek(by: forward ? 10 : -10) != nil else { return }
            Theme.Haptics.selection()
            flashSeekBadge(forward ? "+١٠ ث" : "−١٠ ث")
            return
        }
        guard kind == .photo, imageView.image != nil, !zoomScroll.isZooming else { return }
        if isZoomedIn {
            zoomScroll.setZoomScale(zoomScroll.minimumZoomScale, animated: true)
            return
        }
        let target = min(ViewerPageView.maximumZoom,
                         max(ViewerPageView.doubleTapZoomFloor, zoomThatFillsThePage()))
        let point = gesture.location(in: zoomView)
        zoomScroll.zoom(to: zoomRect(targetScale: target, centeredAt: point), animated: true)
    }

    // MARK: - Zoom maths

    /// Put the zoom back to fit. Runs before any frame or image change.
    func resetZoom() {
        zoomScroll.setZoomScale(zoomScroll.minimumZoomScale, animated: false)
        zoomScroll.contentOffset = .zero
        zoomScroll.contentInset = .zero
        lastReportedZoomed = false
    }

    private func zoomThatFillsThePage() -> CGFloat {
        let rect = photoRect
        guard rect.width > 0, rect.height > 0 else { return ViewerPageView.doubleTapZoomFloor }
        return max(bounds.width / rect.width, bounds.height / rect.height)
    }

    /// The rect the picture occupies inside `zoomView`, letterbox removed.
    private var photoRect: CGRect {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else {
            return zoomView.bounds
        }
        return ViewerPageView.aspectFitRect(for: size, in: zoomView.bounds)
    }

    static func aspectFitRect(for imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2,
                      y: bounds.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    /// The rect the scroll view zooms to for a tap. Apple's own helper assumes the
    /// content fills the scroll view and has no clamp; with letterboxed pictures
    /// that zooms into black and pushes the tapped point to an edge.
    func zoomRect(targetScale: CGFloat, centeredAt point: CGPoint) -> CGRect {
        let photo = photoRect
        // A tap in the letterbox becomes the nearest point on the picture.
        let centre = CGPoint(x: min(max(point.x, photo.minX), photo.maxX),
                             y: min(max(point.y, photo.minY), photo.maxY))
        var size = CGSize(width: zoomScroll.bounds.width / targetScale,
                          height: zoomScroll.bounds.height / targetScale)
        // Never ask for more than the picture has on an axis.
        size.width = min(size.width, photo.width)
        size.height = min(size.height, photo.height)

        var origin = CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2)
        if photo.width > size.width {
            origin.x = min(max(origin.x, photo.minX), photo.maxX - size.width)
        } else {
            origin.x = photo.midX - size.width / 2
        }
        if photo.height > size.height {
            origin.y = min(max(origin.y, photo.minY), photo.maxY - size.height)
        } else {
            origin.y = photo.midY - size.height / 2
        }
        return CGRect(origin: origin, size: size)
    }

    private func reportZoomState() {
        let zoomed = isZoomedIn
        guard zoomed != lastReportedZoomed else { return }
        lastReportedZoomed = zoomed
        onZoomStateChanged?(self, zoomed)
    }

    /// Zoomed past the screen's own pixels there is nothing sharper to show, so
    /// ask for a decode at the zoomed size once the gesture settles.
    private func scheduleHighResolutionRequest() {
        guard kind == .photo, let item else { return }
        zoomRequestWork?.cancel()
        zoomRequestWork = nil

        guard isZoomedIn else {
            // Back at fit: put the screen-size decode back.
            if highResolutionRequested,
               let fitted = ViewerImageStore.shared.cachedImage(for: item, box: box) {
                imageView.image = fitted
            }
            highResolutionRequested = false
            return
        }
        guard zoomScroll.zoomScale >= ViewerPageView.highResolutionFloor,
              !highResolutionRequested else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isZoomedIn, let item = self.item else { return }
            let zoomBox = CGSize(width: self.box.width * self.zoomScroll.zoomScale,
                                 height: self.box.height * self.zoomScroll.zoomScale)
            guard ViewerImageStore.maxPixel(for: item, in: zoomBox)
                    > ViewerImageStore.maxPixel(for: item, in: self.box) else { return }
            self.highResolutionRequested = true
            let token = self.generation
            ViewerImageStore.shared.load(item: item, box: zoomBox) { [weak self] image in
                guard let self, self.generation == token, self.item?.id == item.id, let image else { return }
                self.imageView.image = image
            }
        }
        zoomRequestWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
}

extension ViewerPageView: UIScrollViewDelegate {

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        kind == .photo ? zoomView : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        reportZoomState()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportZoomState()
        scheduleHighResolutionRequest()
    }
}
