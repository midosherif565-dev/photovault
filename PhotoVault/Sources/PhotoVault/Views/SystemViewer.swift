import SwiftUI
import UIKit
import QuickLook
import VaultCore

/// The viewer, built on QuickLook.
///
/// QuickLook gives the app the system's own picture zoom, the system's video
/// player with its scrubber and full screen button, and one strip that turns
/// from a photo to a video without changing viewers. What it cannot do is read
/// an encrypted file, so this wrapper writes the page out in the clear before
/// QuickLook asks for it, and takes every copy away again when the viewer
/// closes.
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

/// Feeds QuickLook decrypted files and keeps track of the copies.
///
/// The rule this class holds: a page is answered with its own decrypted file or
/// with nothing at all. There is no stand-in image, because a stand-in on screen
/// reads as the app being slow or broken. A photo is small enough to decrypt
/// while QuickLook waits; a video is written ahead of the swipe, and the page is
/// put back the moment its file lands.
final class SystemViewerModel: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    /// How long a photo QuickLook is waiting on may hold the answer back.
    /// A photo is normally written in a fraction of that; anything slower is
    /// handed the empty path and put back when its file lands, because a screen
    /// that stops answering reads as a hung app.
    private static let waitCeiling: DispatchTimeInterval = .milliseconds(1500)
    /// Copies kept on disk around the page on screen: three either side, so a
    /// fast swipe back and forth never re-decrypts anything.
    private static let window = 3

    private let pages: [VaultItem]
    private let app: AppModel
    private let onFailure: () -> Void
    private weak var controller: QLPreviewController?

    /// The page on screen. Everything else is measured from it: what is written
    /// out next, and what is deleted.
    private var anchor: Int
    /// One decrypt at a time in the background. Two at once on a long video is
    /// twice the disk traffic for a page nobody has looked at yet.
    private let queue = DispatchQueue(label: "com.mohamed.photovault.preview", qos: .userInitiated)
    /// The page on screen is written here, on its own lane, so it is never
    /// queued behind the pages being prepared for later.
    private let urgent = DispatchQueue(label: "com.mohamed.photovault.preview.urgent", qos: .userInitiated)
    /// The writes in flight, so the same page is never written twice at once.
    private let lock = NSLock()
    private var tickets: [UUID: Ticket] = [:]
    /// The pages QuickLook already holds a real file for. A page in here never
    /// needs the reload that puts a late file in place, and reloading it anyway
    /// would flash the screen for nothing.
    private var served: Set<UUID> = []
    private var stopped = false

    /// One write, and the thread waiting for it.
    private final class Ticket {
        let id: UUID
        let done = DispatchSemaphore(value: 0)
        var url: URL?
        init(id: UUID) { self.id = id }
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
        prepare(from: start, direction: 1)
    }

    /// Every decrypted copy goes when the viewer closes.
    func cleanUp() {
        stopped = true
        app.clearPreviewFiles()
    }

    // MARK: - QLPreviewControllerDataSource

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        pages.count
    }

    /// The whole guarantee of this viewer is in this method: what comes back is
    /// the page's own decrypted file. There is no placeholder branch.
    ///
    /// - A page QuickLook is showing (or is about to show) is answered after its
    ///   file exists: a photo is decrypted right here, on the calling thread,
    ///   which costs a fraction of a second; a video is normally already written
    ///   by the prefetch, and if it is not, this waits for it.
    /// - A page QuickLook is only asking about for the thumbnail strip is
    ///   answered with its file when that file already exists. When it does not,
    ///   the answer is the page's own path, which is empty until the user
    ///   arrives: the strip shows an empty cell, and the page is written the
    ///   moment it becomes the page on screen. That is what keeps the library
    ///   from being decrypted by a strip that asks about all of it.
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        guard let page = page(at: index) else {
            // numberOfPreviewItems is the same array, so this cannot happen;
            // an empty path is still safer than a crash.
            return SystemPreviewItem(url: FileManager.default.temporaryDirectory, title: "", index: index)
        }
        let showing = index == anchor || index == controller.currentPreviewItemIndex
        if index == controller.currentPreviewItemIndex {
            arrive(at: index)
        }
        if let url = file(for: page, waiting: showing) {
            lock.lock()
            served.insert(page.id)
            lock.unlock()
            return SystemPreviewItem(url: url, title: title(for: page), index: index)
        }
        if showing, !writing(page) {
            // The write failed after its retry. A write that is merely still
            // going is not a failure: it puts the page back when it lands.
            DispatchQueue.main.async { [weak self] in self?.onFailure() }
        }
        return SystemPreviewItem(url: app.previewDestination(for: page), title: title(for: page), index: index)
    }

    // MARK: - QLPreviewControllerDelegate

    func previewController(_ controller: QLPreviewController, didUpdate previewItem: QLPreviewItem?) {
        guard let item = previewItem as? SystemPreviewItem,
              pages.indices.contains(item.index) else { return }
        // The page on screen moved. This is the signal the thumbnail strip
        // cannot fake, and it is what starts the next pages.
        arrive(at: item.index)
        let page = pages[item.index]
        if app.cachedPreviewURL(for: page.id) == nil {
            // QuickLook asked before its file was there. Starting the write is
            // enough: the page is put back when the write lands.
            _ = file(for: page, waiting: false)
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
        let direction = index > anchor ? 1 : -1
        anchor = index
        // The copies that are now out of the window go before anything new is
        // written, so a long look through a library never leaves more than the
        // window behind.
        release(around: index)
        prepare(from: index, direction: direction)
    }

    /// Writes the page on screen, then the way the finger is going, then the
    /// other way, then the two beyond those. One queue, in this order, so the
    /// page that is about to be looked at is never behind a page that is not.
    private func prepare(from index: Int, direction: Int) {
        for offset in PreviewExport.prefetchOrder(direction: direction) {
            guard let page = page(at: index + offset) else { continue }
            _ = file(for: page, waiting: false)
        }
    }

    /// The copies kept: the page on screen and three either side.
    private func release(around index: Int) {
        var keep: Set<UUID> = []
        for offset in -Self.window...Self.window {
            if let page = page(at: index + offset) { keep.insert(page.id) }
        }
        app.releasePreviewFiles(keeping: keep)
        // The pages that left the window are no longer served either, so
        // coming back to one answers it from its file again.
        lock.lock()
        served.formIntersection(keep)
        lock.unlock()
    }

    // MARK: - Writing

    /// The page's decrypted file, starting the write if there is not one.
    ///
    /// `waiting` is the difference between a page QuickLook is showing and a
    /// page it is only preparing: the first is written first and, if it is a
    /// photo, waited on for a moment; the second returns nil immediately and
    /// the write carries on in the background.
    private func file(for page: VaultItem, waiting: Bool) -> URL? {
        if let ready = app.cachedPreviewURL(for: page.id) { return ready }

        lock.lock()
        var ticket = tickets[page.id]
        let mine = ticket == nil
        if mine {
            ticket = Ticket(id: page.id)
            tickets[page.id] = ticket
        }
        lock.unlock()
        guard let ticket else { return nil }

        if mine {
            if waiting {
                urgent.async { [weak self] in self?.run(ticket, page: page) }
            } else {
                queue.async { [weak self] in self?.run(ticket, page: page) }
            }
        }
        // A photo is small enough to wait for: a moment of waiting is cheaper
        // than a page that comes up empty. A video is not, and holding the
        // screen on one is exactly what makes an app look hung, so a video that
        // is not ready is left to the reload when its file lands.
        guard waiting, page.kind == .photo else { return nil }
        _ = ticket.done.wait(timeout: .now() + Self.waitCeiling)
        lock.lock()
        let url = ticket.url
        lock.unlock()
        return url ?? app.cachedPreviewURL(for: page.id)
    }

    private func writing(_ page: VaultItem) -> Bool {
        lock.lock()
        let inFlight = tickets[page.id] != nil
        lock.unlock()
        return inFlight
    }

    private func run(_ ticket: Ticket, page: VaultItem) {
        var url = app.previewURL(for: page)
        if url == nil, !stopped {
            // One retry. A write that lost a race with the folder being purged
            // is worth a second attempt before the page is called broken.
            url = app.previewURL(for: page)
        }
        lock.lock()
        ticket.url = url
        tickets.removeValue(forKey: ticket.id)
        lock.unlock()
        // The waiting thread is released before anything touches the main
        // queue, so a page waiting here can never deadlock on a hop to main.
        ticket.done.signal()
        if stopped {
            // The viewer closed while this was being written: the file it just
            // made is one nobody asked for.
            app.dropPreviewFile(for: page)
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.written(page)
        }
    }

    /// Puts the page back once its file lands, if that page is still the page
    /// on screen.
    private func written(_ page: VaultItem) {
        guard !stopped, let controller else { return }
        guard app.cachedPreviewURL(for: page.id) != nil else { return }
        lock.lock()
        let alreadyServed = served.contains(page.id)
        lock.unlock()
        // The page already had its file when QuickLook asked: nothing to put
        // back, and a reload here would only flash the screen.
        guard !alreadyServed else { return }
        let index = controller.currentPreviewItemIndex
        guard let showing = self.page(at: index), showing.id == page.id else { return }
        controller.reloadData()
        controller.currentPreviewItemIndex = index
        // QuickLook can reset the index while it reloads. One more attempt on
        // the next turn of the run loop, and only while the user is still on
        // this page: a swipe during the reload wins.
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller, self.anchor == index else { return }
            if controller.currentPreviewItemIndex != index {
                controller.currentPreviewItemIndex = index
            }
        }
        prepare(from: index, direction: 1)
    }
}
