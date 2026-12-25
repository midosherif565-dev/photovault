import SwiftUI
import UIKit
import QuickLook
import VaultCore

/// The viewer, built on QuickLook.
///
/// QuickLook gives the app the system's own picture zoom, the system's video
/// player with its scrubber and full screen button, and one strip that turns
/// from a photo to a video without changing viewers. What it cannot do is read
/// an encrypted file, so this wrapper writes the page on screen out in the
/// clear first, and takes every copy away again when the viewer closes.
struct SystemViewer: View {
    @ObservedObject var model: AppModel
    let startItem: VaultItem
    let items: [VaultItem]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// The scrim lives on RootView, and this cover sits above RootView, so the
    /// app switcher snapshot of an open page was the page. Repeated here, above
    /// QuickLook, which is where the page actually is now.
    @State private var captured = UIScreen.main.isCaptured

    /// Built once the first page is on disk. Before that there is nothing for
    /// QuickLook to show, and an empty QuickLook screen is worse than a moment
    /// of "opening".
    @State private var viewer: SystemViewerModel?
    @State private var failed = false

    var body: some View {
        ZStack {
            Theme.viewer
                .ignoresSafeArea()

            if failed {
                failure
            } else if let viewer {
                // Inside the safe area, so QuickLook's own bar clears the notch;
                // the black behind it still runs edge to edge.
                SystemPreviewHost(viewer: viewer)
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(Theme.onViewer)
            }

            if viewer != nil && !failed {
                closeButton
            }
        }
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
            // Leaving the app is a lock in everything but name: nothing this
            // viewer decrypted stays on disk behind the scrim.
            if phase != .active {
                model.clearPreviewFiles()
            }
        }
        .task { await open() }
        .onDisappear {
            viewer?.cleanUp()
            model.clearPreviewFiles()
        }
    }

    /// Our own close, because QuickLook only draws its Done button when it
    /// presents itself, and it is a child here so the privacy scrim can sit
    /// above it. It sits in the leading corner of whatever direction the app is
    /// in, which is the one corner QuickLook's share button never takes: that
    /// one is trailing, so it mirrors to the other side with the language.
    private var closeButton: some View {
        VStack {
            HStack {
                Button {
                    Theme.Haptics.tap()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.onViewer)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(T.close)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.top, Theme.Space.s)
    }

    private var failure: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.inkTertiary)
            Text(T.couldNotOpen)
                .font(Theme.Text.body)
                .foregroundStyle(Theme.onViewer)
                .multilineTextAlignment(.center)
            Button(T.done) { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .padding(Theme.Space.l)
    }

    // MARK: - Opening

    private func open() async {
        let all = pages()
        guard !all.isEmpty else {
            failed = true
            return
        }
        let start = PreviewExport.startIndex(of: startItem.id,
                                             in: all,
                                             preferred: startItemIndex())
        let item = all[start]
        let model = self.model
        let url = await Task.detached(priority: .userInitiated) {
            model.previewURL(for: item)
        }.value
        guard let url else {
            failed = true
            return
        }
        // Closed while the first page was being written: the copy that landed
        // after the viewer had gone is still a copy.
        guard !Task.isCancelled else {
            model.clearPreviewFiles()
            return
        }
        // A type QuickLook has no previewer for would leave the screen empty,
        // which is exactly the case the failure card is for.
        let probe = SystemPreviewItem(url: url, title: "", index: start)
        guard QLPreviewController.canPreview(probe) else {
            failed = true
            return
        }
        viewer = SystemViewerModel(pages: all, startIndex: start, app: model) { [self] in
            failed = true
        }
    }

    /// The order the strip follows. The viewer is opened on the library, on a
    /// filtered album, on search results and on Recently Deleted, and the set
    /// follows the one it was opened in: a deleted item pages through the
    /// deleted items, not into the library.
    private func pages() -> [VaultItem] {
        let valid: Set<UUID> = startItem.deletedAt != nil
            ? Set(model.deletedItems.map { $0.id })
            : Set(model.items.map { $0.id })
        let kept = items.filter { valid.contains($0.id) }
        if kept.isEmpty { return [startItem] }
        return kept
    }

    /// Where the item sat in the list the viewer was opened from, so a page
    /// that has just gone still opens on the place next to it.
    private func startItemIndex() -> Int {
        items.firstIndex(where: { $0.id == startItem.id }) ?? 0
    }
}

// MARK: - QuickLook host

/// QuickLook as a child controller rather than a presented one: the privacy
/// scrim has to be able to cover it, and a presented controller would sit above
/// the SwiftUI hierarchy the scrim lives in.
private struct SystemPreviewHost: UIViewControllerRepresentable {
    let viewer: SystemViewerModel

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = viewer
        controller.delegate = viewer
        viewer.start(controller)
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

/// One page, as QuickLook sees it: a file URL and a name.
final class SystemPreviewItem: NSObject, QLPreviewItem {
    let url: URL
    let title: String
    /// The page in the strip this item stands for, so a callback from
    /// QuickLook can be matched to an item without comparing URLs.
    let index: Int

    init(url: URL, title: String, index: Int) {
        self.url = url
        self.title = title
        self.index = index
    }

    var previewItemURL: URL? { url }
    var previewItemTitle: String? { title }
}

/// Feeds QuickLook one decrypted file at a time and keeps track of the copies.
///
/// The rule this class exists to hold: the page on screen, and the one after
/// it, are the only pages ever written out. QuickLook also asks for the pages
/// in its thumbnail strip, and those are answered with the waiting card until
/// the user actually arrives on them.
final class SystemViewerModel: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private let pages: [VaultItem]
    private let app: AppModel
    private let onFailure: () -> Void
    private weak var controller: QLPreviewController?

    /// The page on screen. Everything else is measured from it: what is written
    /// out next, and what is deleted.
    private var anchor: Int
    /// One decrypt at a time. Two at once on a long video is twice the disk
    /// traffic for a page nobody has looked at yet.
    private let queue = DispatchQueue(label: "com.mohamed.photovault.preview", qos: .userInitiated)
    private var writing: Set<UUID> = []
    private var stopped = false
    /// The card shown while a page is being written. It holds nothing of the
    /// user's, and it goes with the rest of the copies when a viewer closes.
    private static var waitingPath: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultPlayback", isDirectory: true)
            .appendingPathComponent("waiting.png", isDirectory: false)
    }

    /// The card's URL, written if it is not there. A vault open purges the
    /// playback folder, so the file is checked rather than remembered.
    private var waiting: URL {
        let url = SystemViewerModel.waitingPath
        if !FileManager.default.fileExists(atPath: url.path) {
            SystemViewerModel.writeWaitingCard(to: url)
        }
        return url
    }

    init(pages: [VaultItem], startIndex: Int, app: AppModel, onFailure: @escaping () -> Void) {
        self.pages = pages
        self.anchor = startIndex
        self.app = app
        self.onFailure = onFailure
        super.init()
    }

    func start(_ controller: QLPreviewController) {
        self.controller = controller
        let start = anchor
        controller.currentPreviewItemIndex = start
        // QuickLook can drop the index back to the first page while its view
        // loads, so the page that was tapped is put back once. If the user has
        // moved by then, the anchor has moved with them and this does nothing.
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard self.anchor == start, controller.currentPreviewItemIndex != start else { return }
            controller.currentPreviewItemIndex = start
        }
        // The page after the one opening, so the first swipe finds a file
        // already there instead of the waiting card.
        write(page(at: start + 1))
    }

    /// Every decrypted copy goes when the viewer closes.
    func cleanUp() {
        stopped = true
        app.clearPreviewFiles()
        try? FileManager.default.removeItem(at: SystemViewerModel.waitingPath)
    }

    // MARK: - QLPreviewControllerDataSource

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        pages.count
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        guard let page = page(at: index) else { return card(at: index) }
        // QuickLook asks for the page it is about to show, and it asks for the
        // pages in the strip underneath. Only the first is the user moving: the
        // controller's own index is the page on screen.
        if index == controller.currentPreviewItemIndex {
            arrive(at: index)
        }
        if let url = app.cachedPreviewURL(for: page.id) {
            return SystemPreviewItem(url: url, title: title(for: page), index: index)
        }
        if abs(index - anchor) <= 1 {
            write(page)
        }
        return card(at: index)
    }

    // MARK: - QLPreviewControllerDelegate

    func previewController(_ controller: QLPreviewController, didUpdate previewItem: QLPreviewItem?) {
        guard let item = previewItem as? SystemPreviewItem,
              pages.indices.contains(item.index) else { return }
        // The page on screen moved. This is the signal that cannot be faked by
        // the thumbnail strip asking for a page it is not showing.
        arrive(at: item.index)
        if item.url == waiting {
            // The file landed after QuickLook had already asked for the page,
            // so it has to be written now and put back in place of the card.
            write(page(at: item.index))
        }
    }

    // MARK: - Pages

    private func page(at index: Int) -> VaultItem? {
        pages.indices.contains(index) ? pages[index] : nil
    }

    private func title(for item: VaultItem) -> String {
        Format.longDate(item.capturedAt)
    }

    private func arrive(at index: Int) {
        guard pages.indices.contains(index), index != anchor else { return }
        anchor = index
        release(around: index)
        write(page(at: index + 1))
    }

    /// Three files at most: the page on screen and its two neighbours. A long
    /// look through a library must not leave a decrypted copy of it behind.
    private func release(around index: Int) {
        var keep: Set<UUID> = []
        for offset in -1...1 {
            if let page = page(at: index + offset) { keep.insert(page.id) }
        }
        app.releasePreviewFiles(keeping: keep)
    }

    // MARK: - Writing

    private func write(_ item: VaultItem?) {
        guard let item, !stopped, !writing.contains(item.id) else { return }
        guard app.cachedPreviewURL(for: item.id) == nil else { return }
        writing.insert(item.id)
        let app = self.app
        queue.async { [weak self] in
            let url = app.previewURL(for: item)
            DispatchQueue.main.async {
                guard let self else { return }
                self.writing.remove(item.id)
                guard !self.stopped else { return }
                guard url != nil else {
                    // A page that will not open is worth saying so about only
                    // when it is the page the user is looking at.
                    if self.page(at: self.anchor)?.id == item.id { self.onFailure() }
                    return
                }
                self.refresh(item)
            }
        }
    }

    /// Puts the real file where the waiting card was, if that page is still the
    /// page on screen.
    private func refresh(_ item: VaultItem) {
        guard let controller else { return }
        let index = controller.currentPreviewItemIndex
        guard let showing = page(at: index), showing.id == item.id else { return }
        controller.reloadData()
        controller.currentPreviewItemIndex = index
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard self.anchor == index, controller.currentPreviewItemIndex != index else { return }
            controller.currentPreviewItemIndex = index
        }
        write(page(at: index + 1))
    }

    private func card(at index: Int) -> QLPreviewItem {
        let title = page(at: index).map { self.title(for: $0) } ?? ""
        return SystemPreviewItem(url: waiting, title: title, index: index)
    }

    /// A dark card that says what is happening, so a page that is still being
    /// written shows that instead of a blank screen.
    private static func writeWaitingCard(to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = CGSize(width: 320, height: 480)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let text = T.viewerPreparing as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 17, weight: .medium),
                .foregroundColor: UIColor(white: 0.62, alpha: 1)
            ]
            text.draw(in: CGRect(x: 24, y: size.height / 2 - 12, width: size.width - 48, height: 24),
                      withAttributes: attributes)
        }
        if let data = image.pngData() { try? data.write(to: url, options: .atomic) }
    }
}
