import SwiftUI
import UIKit
import VaultCore

struct AlbumsView: View {
    @State private var showSettings = false

    @ObservedObject var model: AppModel

    private static let columns = [GridItem(.flexible(), spacing: Theme.Space.s),
                                  GridItem(.flexible(), spacing: Theme.Space.s)]

    private var photoCount: Int { model.photoItems.count }
    private var videoCount: Int { model.videoItems.count }
    private var favoriteCount: Int { model.favoriteItems.count }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Self.columns, spacing: Theme.Space.s) {
                NavigationLink {
                    FilteredGridView(model: model,
                                     filter: .photos,
                                     title: T.photos)
                } label: {
                    AlbumCard(model: model, title: T.photos,
                              count: photoCount,
                              symbol: "photo",
                              cover: model.photoItems.first)
                }
                .buttonStyle(PressableStyle(scale: 0.97))

                NavigationLink {
                    FilteredGridView(model: model,
                                     filter: .videos,
                                     title: T.videos)
                } label: {
                    AlbumCard(model: model, title: T.videos,
                              count: videoCount,
                              symbol: "video",
                              cover: model.videoItems.first)
                }
                .buttonStyle(PressableStyle(scale: 0.97))

                NavigationLink {
                    FilteredGridView(model: model,
                                     filter: .favorites,
                                     title: T.favorites)
                } label: {
                    AlbumCard(model: model, title: T.favorites,
                              count: favoriteCount,
                              symbol: "heart",
                              cover: model.favoriteItems.first,
                              accent: true)
                }
                .buttonStyle(PressableStyle(scale: 0.97))

                NavigationLink {
                    RecentlyDeletedView(model: model)
                } label: {
                    AlbumCard(model: model, title: T.recentlyDeleted,
                              count: model.deletedItems.count,
                              symbol: "trash",
                              cover: nil,
                              accent: false)
                }
                .buttonStyle(PressableStyle(scale: 0.97))

                // Saved searches sit with the built in albums, because that is
                // where he looks for an album.
                ForEach(model.smartAlbums) { album in
                    NavigationLink {
                        FilteredGridView(model: model,
                                         filter: .smart(album),
                                         title: album.name)
                    } label: {
                        AlbumCard(model: model, title: album.name,
                                  count: model.items(in: album).count,
                                  symbol: "magnifyingglass",
                                  cover: model.items(in: album).first)
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    .contextMenu {
                        Button(role: .destructive) {
                            model.deleteSmartAlbum(id: album.id)
                        } label: {
                            Label(T.delete, systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.top, Theme.Space.xs)
            .padding(.bottom, Theme.Space.bottomBarInset)
        }
        .scrollIndicators(.hidden)
        .noticeInset(model)
        .navigationTitle(T.albums)
        .navigationBarTitleDisplayMode(.large)
        // Settings used to be reachable only from the library tab.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CircleIconButton(symbol: "gearshape", size: 34) {
                    showSettings = true
                }
                .accessibilityLabel(T.settingsHint)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model)
        }
        .task { model.loadSmartAlbums() }
        .onChange(of: model.items) { _, _ in model.loadSmartAlbums() }
    }
}

/// An album is one picture, not a row of text: a cover, a scrim, and the name
/// sitting on the picture the way Photos does it.
struct AlbumCard: View {
    @ObservedObject var model: AppModel
    let title: String
    let count: Int
    let symbol: String
    let cover: VaultItem?
    var accent: Bool = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            coverImage
            LinearGradient(colors: [.clear, .black.opacity(0.62)],
                           startPoint: .center,
                           endPoint: .bottom)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(Theme.Text.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(Theme.Text.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(Theme.Space.s)
        }
        .frame(height: 168)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.7)
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var coverImage: some View {
        if let cover {
            CoverThumbnail(model: model, item: cover)
        } else {
            ZStack {
                LinearGradient(colors: [Theme.accentWash, Theme.surfaceSunken],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(accent ? Theme.accent : Theme.inkTertiary)
            }
        }
    }
}

/// A single decrypted thumbnail used as an album cover.
struct CoverThumbnail: View {
    @ObservedObject var model: AppModel
    let item: VaultItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.surfaceSunken
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipped()
        .task(id: item.id) {
            guard image == nil else { return }
            model.thumbnails.load(item.id) { loaded in
                if let loaded { image = loaded }
            }
        }
    }
}
