import SwiftUI
import UIKit
import AVKit
import VaultCore

/// The full-screen viewer. Black, chrome that gets out of the way, a swipe to
/// move between photos, a swipe down to leave, and pinch or double tap to zoom.
struct AssetViewerView: View {
    @ObservedObject var model: AppModel
    let startItem: VaultItem
    let items: [VaultItem]

    @Environment(\.dismiss) private var dismiss

    @State private var currentID: UUID
    @State private var chromeVisible = true
    @State private var pageOffset: CGFloat = 0
    @State private var dragDown: CGFloat = 0
    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var committedPan: CGSize = .zero
    @State private var confirmDelete = false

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

    private var position: Int {
        (pages.firstIndex(where: { $0.id == currentID }) ?? 0) + 1
    }

    private var zoomed: Bool { scale > 1.01 }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.viewer
                    .opacity(backdropOpacity)
                    .ignoresSafeArea()

                page(for: current)
                    .scaleEffect(scale)
                    .offset(x: pageOffset + pan.width, y: dragDown + pan.height)
                    .animation(Theme.Motion.soft, value: zoomed)
                    .contentShape(Rectangle())
                    .gesture(gestures(in: geometry.size))

                chrome
                    .opacity(chromeVisible ? 1 : 0)
                    .allowsHitTesting(chromeVisible)
            }
        }
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(.hidden)
    }

    private var backdropOpacity: Double {
        let fade = max(0, min(1, 1 - Double(abs(dragDown)) / 400))
        return chromeVisible ? 1 : 0.96 * fade + 0.04
    }

    // MARK: - Page content

    @ViewBuilder
    private func page(for item: VaultItem) -> some View {
        if item.kind == .video {
            VideoPage(model: model, item: item)
                .id(item.id)
        } else {
            PhotoPage(model: model, item: item)
                .id(item.id)
        }
    }

    // MARK: - Chrome

    private var chrome: some View {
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
                    model.toggleFavorite(current.id)
                } label: {
                    chromeButton(symbol: current.isFavorite ? "heart.fill" : "heart",
                                 tint: current.isFavorite ? Theme.accentBright : Theme.onViewer)
                }
                .accessibilityLabel(current.isFavorite ? "شيل من المفضلة" : "ضيف للمفضلة")
                Button {
                    model.exportToLibrary(current.id)
                } label: {
                    chromeButton(symbol: "arrow.down.to.line")
                }
                .accessibilityLabel("احفظ في Photos")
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
            .padding(.horizontal, Theme.Space.l)
            .padding(.top, Theme.Space.xs)

            Spacer(minLength: 0)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(Format.relativeDay(current.capturedAt))
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.onViewer)
                    Text(captionDetail)
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.onViewerSecondary)
                        .environment(\.layoutDirection, .leftToRight)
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
            .background(Circle().fill(Color.white.opacity(0.10)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
    }

    // MARK: - Gestures

    private func gestures(in size: CGSize) -> some Gesture {
        let drag = DragGesture(minimumDistance: 12)
            .onChanged { value in
                if zoomed {
                    pan = CGSize(width: committedPan.width + value.translation.width,
                                 height: committedPan.height + value.translation.height)
                    return
                }
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                if horizontal {
                    pageOffset = value.translation.width * 0.75
                } else if value.translation.height > 0 {
                    dragDown = value.translation.height
                }
            }
            .onEnded { value in
                if zoomed {
                    committedPan = pan
                    return
                }
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                if horizontal {
                    let threshold = size.width * 0.22
                    if value.translation.width < -threshold {
                        step(forward: true)
                    } else if value.translation.width > threshold {
                        step(forward: false)
                    } else {
                        withAnimation(Theme.Motion.settle) { pageOffset = 0 }
                    }
                } else if value.translation.height > 140 {
                    dismiss()
                } else {
                    withAnimation(Theme.Motion.settle) { dragDown = 0 }
                }
            }

        let pinch = MagnifyGesture()
            .onChanged { value in
                scale = min(4, max(1, committedScale * value.magnification))
            }
            .onEnded { _ in
                if scale < 1.05 {
                    withAnimation(Theme.Motion.settle) {
                        scale = 1
                        pan = .zero
                        committedPan = .zero
                    }
                }
                committedScale = scale
            }

        let taps = TapGesture(count: 2)
            .onEnded { toggleZoom() }
            .exclusively(before: TapGesture(count: 1).onEnded {
                withAnimation(Theme.Motion.soft) { chromeVisible.toggle() }
            })

        return drag.simultaneously(with: pinch).simultaneously(with: taps)
    }

    private func toggleZoom() {
        withAnimation(Theme.Motion.settle) {
            if zoomed {
                scale = 1
                committedScale = 1
                pan = .zero
                committedPan = .zero
            } else {
                scale = 2.4
                committedScale = 2.4
            }
        }
    }

    private func step(forward: Bool) {
        guard let index = pages.firstIndex(where: { $0.id == currentID }) else { return }
        let next = forward ? index + 1 : index - 1
        guard pages.indices.contains(next) else {
            withAnimation(Theme.Motion.settle) { pageOffset = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.18)) { pageOffset = 0 }
        currentID = pages[next].id
        scale = 1
        committedScale = 1
        pan = .zero
        committedPan = .zero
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

// MARK: - Pages

struct PhotoPage: View {
    @ObservedObject var model: AppModel
    let item: VaultItem

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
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
        .task(id: item.id) {
            guard image == nil, !failed else { return }
            let model = self.model
            let id = item.id
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = model.mediaData(for: id),
                      let scaled = MediaProbe.downsampledImage(data, maxPixelSize: 2400) else { return nil }
                return UIImage(cgImage: scaled)
            }.value
            if let decoded {
                withAnimation(Theme.Motion.soft) { image = decoded }
            } else {
                failed = true
            }
        }
    }
}

struct VideoPage: View {
    @ObservedObject var model: AppModel
    let item: VaultItem

    @State private var url: URL?

    var body: some View {
        Group {
            if let url {
                VideoPlayerView(url: url)
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(Theme.onViewerSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            guard url == nil else { return }
            let model = self.model
            let item = self.item
            let exported: URL? = await Task.detached(priority: .userInitiated) { () -> URL? in
                model.playbackURL(for: item)
            }.value
            url = exported
        }
        .onDisappear {
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
