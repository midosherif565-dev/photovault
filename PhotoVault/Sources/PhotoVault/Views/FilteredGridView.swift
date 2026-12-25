import SwiftUI
import VaultCore

struct FilteredGridView: View {
    @ObservedObject var model: AppModel
    let items: [VaultItem]
    let title: String

    @State private var viewing: VaultItem?
    @Namespace private var zoom

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gridGap),
                                       count: 3)

    var body: some View {
        ScrollView {
            if items.isEmpty {
                EmptyState(symbol: "rectangle.stack",
                           title: T.albumEmptyTitle,
                           message: T.albumEmptyBody)
            } else {
                LazyVGrid(columns: Self.columns, spacing: Theme.Space.gridGap) {
                    ForEach(items) { item in
                        Button {
                            viewing = item
                        } label: {
                            AssetCell(item: item, loader: model.thumbnails)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .matchedTransitionSource(id: item.id, in: zoom)
                    }
                }
                .padding(.bottom, 116)
            }
        }
        .scrollIndicators(.hidden)
        .background(Theme.canvas)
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
