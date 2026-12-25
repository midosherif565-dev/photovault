import SwiftUI
import UIKit
import VaultCore

/// One tile in the grid. Square, nearly touching its neighbours, with the
/// metadata kept to two small marks so the photo itself is the only thing
/// asking for attention.
struct AssetCell: View {
    let item: VaultItem
    let loader: ThumbnailLoader
    var selected: Bool = false
    var selecting: Bool = false

    @State private var image: UIImage?
    @State private var failed = false
    @State private var appeared = false

    /// What VoiceOver reads. The tile used to announce "photo, button" for
    /// every cell in the grid, with no date and nothing about video, favourite
    /// or selection.
    private var accessibilityDescription: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_EG")
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        var parts = [formatter.string(from: item.capturedAt)]
        if item.kind == .video { parts.append(T.videoLabel) }
        if item.isFavorite { parts.append(T.inFavorites) }
        if item.deletedAt != nil { parts.append(T.inDeleted) }
        if selecting { parts.append(selected ? T.selectedYes : T.selectedNo) }
        return parts.joined(separator: "، ")
    }

    var body: some View {
        content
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
                            .font(.system(size: 9))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Theme.inkTertiary.opacity(failed ? 0.9 : 0.55))
                .padding(4)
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
                    if item.kind == .video {
                        badge(symbol: "video.fill")
                    }
                    Spacer(minLength: 0)
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19, weight: .regular))
                            .foregroundStyle(selected ? Theme.accent : Color.white)
                            .background(
                                Circle()
                                    .fill(selected ? Color.white : Color.black.opacity(0.25))
                                    .frame(width: 17, height: 17)
                            )
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    }
                }
                Spacer(minLength: 0)
                HStack {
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
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .contentShape(Rectangle())
        .animation(Theme.Motion.soft, value: selected)
        .animation(Theme.Motion.soft, value: image == nil)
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

    private func badge(symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(4)
            .background(Circle().fill(.black.opacity(0.35)))
    }
}
