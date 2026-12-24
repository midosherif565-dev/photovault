import SwiftUI
import VaultCore

struct SearchView: View {
    @ObservedObject var model: AppModel

    @State private var query = ""
    @State private var onlyFavorites = false
    @State private var onlyVideos = false
    @State private var viewing: VaultItem?
    @Namespace private var zoom

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gridGap),
                                       count: 3)

    private var results: [VaultItem] {
        model.items.filter { item in
            if onlyFavorites && !item.isFavorite { return false }
            if onlyVideos && item.kind != .video { return false }
            if query.isEmpty { return true }
            let haystack = Format.monthTitle(item.capturedAt) + " " + Format.dayTitle(item.capturedAt)
            return haystack.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.xs) {
                    FilterChip(title: T.favorites, isOn: $onlyFavorites)
                    FilterChip(title: T.videos, isOn: $onlyVideos)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Space.m)

                if results.isEmpty {
                    EmptyState(symbol: "magnifyingglass",
                               title: T.noResultsTitle,
                               message: T.noResultsBody)
                } else {
                    HStack {
                        Text(T.albumCount(results.count))
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Theme.Space.m)

                    LazyVGrid(columns: Self.columns, spacing: Theme.Space.gridGap) {
                        ForEach(results) { item in
                            Button {
                                viewing = item
                            } label: {
                                AssetCell(item: item, loader: model.thumbnails)
                            }
                            .buttonStyle(PressableStyle(scale: 0.97))
                            .matchedTransitionSource(id: item.id, in: zoom)
                        }
                    }
                }
            }
            .padding(.top, Theme.Space.xs)
            .padding(.bottom, 116)
        }
        .scrollIndicators(.hidden)
        .background(Theme.canvas)
        .navigationTitle(T.search)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, prompt: T.searchPrompt)
        .fullScreenCover(item: $viewing) { item in
            AssetViewerView(model: model, startItem: item, items: results)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }
}

struct FilterChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            Theme.Haptics.tap()
            withAnimation(Theme.Motion.soft) { isOn.toggle() }
        } label: {
            HStack(spacing: 5) {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(title)
                    .font(Theme.Text.label)
            }
            .foregroundStyle(isOn ? Theme.accent : Theme.inkSecondary)
            .padding(.horizontal, Theme.Space.s)
            .frame(height: 34)
            .background(
                Capsule()
                    .fill(isOn ? Theme.accentWash : Theme.surface)
                    .overlay(Capsule().strokeBorder(isOn ? Theme.accentHairline : Theme.hairline,
                                                    lineWidth: 0.7))
            )
        }
        .buttonStyle(PressableStyle())
    }
}
