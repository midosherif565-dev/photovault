import SwiftUI
import VaultCore

/// Which slice of the vault an album shows. Resolved live from the model, so
/// favouriting or deleting an item inside the album is reflected at once
/// instead of leaving a stale snapshot behind.
enum AlbumFilter: Equatable {
    case photos, videos, favorites
    /// A saved search. Stored as words and switches, resolved live, so the
    /// album keeps matching as the library grows.
    case smart(SmartAlbum)
}

struct FilteredGridView: View {
    @ObservedObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    let filter: AlbumFilter
    let title: String

    @State private var viewing: VaultItem?
    @Namespace private var zoom


    private var items: [VaultItem] {
        switch filter {
        case .photos: return model.photoItems
        case .videos: return model.videoItems
        case .favorites: return model.favoriteItems
        case .smart(let album): return model.items(in: album)
        }
    }

    private var isRegularWidth: Bool { sizeClass == .regular }

    var body: some View {
        ScrollView {
            if items.isEmpty {
                EmptyState(symbol: "rectangle.stack",
                           title: T.filteredEmptyTitle,
                           message: T.filteredEmptyBody)
            } else {
                LazyVGrid(columns: ThumbnailGrid.columns(regular: isRegularWidth), spacing: ThumbnailGrid.gap) {
                    ForEach(items) { item in
                        Button {
                            Theme.Haptics.press()
                            viewing = item
                        } label: {
                            AssetCell(item: item, loader: model.thumbnails)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .matchedTransitionSource(id: item.id, in: zoom)
                        .contextMenu {
                            Button {
                                model.toggleFavorite(item.id)
                            } label: {
                                Label(item.isFavorite ? T.unfavorite : T.favorite,
                                      systemImage: item.isFavorite ? "heart.slash" : "heart.fill")
                            }
                            Button {
                                viewing = item
                            } label: {
                                Label(T.openItem, systemImage: "eye")
                            }
                            Button(role: .destructive) {
                                model.delete(item.id)
                            } label: {
                                Label(T.delete, systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.bottom, Theme.Space.bottomBarInset)
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $viewing) { item in
            // The viewer is left to right on purpose. The app is RTL everywhere
            // else, and inside an RTL container SwiftUI mirrors offset(x:) and
            // the drag translation, so a photo moved against the finger.
            AssetViewerView(model: model, startItem: item, items: items)
                .environment(\.layoutDirection, .leftToRight)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }
}
