import SwiftUI
import UIKit
import VaultCore

/// The thumbnail grid every screen shares: equal square cells, four to a row,
/// one gap between columns and the same gap between rows. A row that cannot be
/// filled simply ends. Nothing is stretched to fill a line and no empty slot is
/// ever drawn.
enum ThumbnailGrid {
    static let gap: CGFloat = Theme.Space.gridGap

    /// Four across on a phone, six on an iPad in full width. The phone layout
    /// is untouched: the compact answer is the same four it has always been.
    static func columnCount(regular: Bool) -> Int { regular ? 6 : 4 }

    static func columns(regular: Bool) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gap), count: columnCount(regular: regular))
    }

    static let columns = columns(regular: false)
}

/// One tile in the grid. Square, nearly touching its neighbours, with the
/// metadata kept to two small marks so the photo itself is the only thing
/// asking for attention.
struct AssetCell: View {
    let item: VaultItem
    let loader: ThumbnailLoader
    var selected: Bool = false
    var selecting: Bool = false

    @State private var image: UIImage?
    @State private var duration: Double?
    @State private var failed = false
    @State private var appeared = false

    /// What VoiceOver reads. The tile used to announce "photo, button" for
    /// every cell in the grid, with no date and nothing about video, favourite
    /// or selection.
    private var accessibilityDescription: String {
        // "صورة" or "فيديو" first, then the date: the cell used to open with a
        // date, and said "selected" in its label and again as a trait.
        var parts = [item.kind == .video ? T.videoLabel : T.photoLabel,
                     Format.longDate(item.capturedAt)]
        if item.isFavorite { parts.append(T.inFavorites) }
        if item.deletedAt != nil { parts.append(T.inDeleted) }
        return parts.joined(separator: "، ")
    }

    var body: some View {
        // The square is the cell's layout, not the picture. The image is an
        // overlay of that square, so no asset can make its own cell a different
        // size and leave the row ragged.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipShape(Rectangle())
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var content: some View {
        ZStack {
            Rectangle().fill(Theme.surfaceSunken)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                // A thumbnail that could not be read left a grey square with
                // nothing on it, which reads as a photo that is still loading.
                VStack(spacing: 4) {
                    Image(systemName: item.kind == .video ? "video" : "photo")
                        .font(.system(size: 17, weight: .light))
                    if failed {
                        Text(T.unreadable)
                            .font(.caption2)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(Theme.inkTertiary.opacity(failed ? 0.9 : 0.55))
                .padding(4)
            }

            // A film's length, bottom left, over a scrim that rises from the
            // bottom edge: no pill, no play triangle.
            if item.kind == .video {
                GeometryReader { proxy in
                    ZStack(alignment: .bottomLeading) {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(colors: [Color.clear, Color.black.opacity(0.55)],
                                           startPoint: .top,
                                           endPoint: .bottom)
                                .frame(height: proxy.size.height * 0.45)
                        }
                        if let text = durationText {
                            Text(text)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.leading, 6)
                                .padding(.bottom, 5)
                        }
                    }
                }
                .allowsHitTesting(false)
            }

            if selecting && !selected {
                Rectangle().fill(Theme.viewer.opacity(0.18))
            }

            if selected {
                Rectangle().fill(Theme.accent.opacity(0.16))
                Rectangle()
                    .strokeBorder(Theme.accent, lineWidth: 2)
            }

            VStack {
                HStack(alignment: .top) {
                    Spacer(minLength: 0)
                    if selecting {
                        // 1.84:1 on a white photo before: a white ring on a
                        // pale disc. Dark disc under a white ring, both ways.
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19, weight: .regular))
                            .foregroundStyle(selected ? Theme.accent : Color.white)
                            .background(
                                Circle()
                                    .fill(selected ? Color.white : Color.black.opacity(0.55))
                                    .frame(width: 17, height: 17)
                            )
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    Spacer(minLength: 0)
                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accentBright)
                            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(5)
        }
        .clipped()
        .animation(Theme.Motion.soft, value: selected)
        .animation(Theme.Motion.soft, value: image == nil)
        .task(id: "duration-\(item.id)") {
            guard item.kind == .video else { return }
            // The length was measured once at import. Only a film imported
            // before that existed falls through to the store, and the store
            // hands it back to the vault so it is never measured twice.
            if let recorded = item.duration, recorded.isFinite, recorded > 0 {
                duration = recorded
                return
            }
            if let known = VideoDurationStore.shared.cached(item.id) {
                duration = known
                return
            }
            VideoDurationStore.shared.duration(for: item) { seconds in
                guard let seconds else { return }
                duration = seconds
            }
        }
        .task(id: item.id) {
            if let cached = loader.cached(item.id) {
                image = cached
                return
            }
            loader.load(item.id) { loaded in
                if let loaded {
                    withAnimation(Theme.Motion.soft) { image = loaded }
                } else {
                    failed = true
                }
            }
        }
    }

    private var durationText: String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return Format.clock(duration)
    }

}
