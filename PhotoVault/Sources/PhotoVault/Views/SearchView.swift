import SwiftUI
import UIKit
import Combine
import PhotosUI
import VaultCore

struct SearchView: View {
    @State private var showSettings = false
    @State private var showPicker = false
    @State private var picks: [PhotosPickerItem] = []

    @ObservedObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var query = ""
    @State private var onlyFavorites = false
    @State private var onlyVideos = false
    @State private var viewing: VaultItem?
    @State private var keyboardUp = false
    @State private var entries: [SearchEntry] = []
    @State private var results: [VaultItem] = []
    @State private var indexing = true
    @State private var generation = 0
    @State private var showSaveAlbum = false
    @State private var albumName = ""
    @Namespace private var zoom


    private var tokens: [String] { SearchIndex.tokens(from: query) }
    private var narrowed: Bool { !tokens.isEmpty || onlyFavorites || onlyVideos }

    private var isRegularWidth: Bool { sizeClass == .regular }

    var body: some View {
        // The grid has to be the scroll view's own child. It used to sit inside
        // a plain VStack, and that stops it being lazy: opening this tab built a
        // cell, and started a thumbnail decrypt, for every photo in the vault at
        // once. On a full library that is the freeze that made this screen look
        // broken.
        ScrollView {
            if !model.isReady {
                opening
            } else if model.items.isEmpty {
                EmptyState(symbol: "photo.stack",
                           title: T.emptyTitle,
                           message: T.searchEmptyBody,
                           actionTitle: T.emptyAction) {
                    showPicker = true
                }
            } else if indexing && results.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
            } else if results.isEmpty && narrowed {
                EmptyState(symbol: "magnifyingglass",
                           title: T.noResultsTitle,
                           message: T.noResultsBody)
            } else {
                LazyVGrid(columns: ThumbnailGrid.columns(regular: isRegularWidth), spacing: ThumbnailGrid.gap) {
                    ForEach(results) { item in
                        Button {
                            Theme.Haptics.press()
                            viewing = item
                        } label: {
                            AssetCell(item: item, loader: model.thumbnails)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .matchedTransitionSource(id: item.id, in: zoom)
                    }
                }
                .padding(.bottom, keyboardUp ? Theme.Space.l : Theme.Space.bottomBarInset)
            }
        }
        .scrollIndicators(.hidden)
        .noticeInset(model)
        .scrollDismissesKeyboard(.immediately)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .photosPicker(isPresented: $showPicker,
                      selection: $picks,
                      maxSelectionCount: 200,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: picks) { _, new in
            guard !new.isEmpty else { return }
            let chosen = new
            picks = []
            Task { await model.handlePickedItems(chosen) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .navigationTitle(T.search)
        .navigationBarTitleDisplayMode(.large)
        // Settings used to be reachable only from the library tab.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if narrowed {
                    CircleIconButton(symbol: "bookmark", size: 34) {
                        albumName = query
                        showSaveAlbum = true
                    }
                    .accessibilityLabel(T.albumSave)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                CircleIconButton(symbol: "gearshape", size: 34) {
                    showSettings = true
                }
                .accessibilityLabel(T.settings)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model)
        }
        // A search worth keeping becomes an album that keeps matching, instead
        // of a list frozen on the day it was saved.
        .alert(T.albumSave, isPresented: $showSaveAlbum) {
            TextField(T.albumName, text: $albumName)
            Button(T.albumSaved) {
                model.saveSmartAlbum(name: albumName,
                                     query: query,
                                     onlyFavorites: onlyFavorites,
                                     onlyVideos: onlyVideos)
                Theme.Haptics.success()
            }
            Button(T.cancel, role: .cancel) {}
        } message: {
            Text(T.albumSaveMessage)
        }
        // Always visible, never hidden by a scroll: this is the whole screen.
        .searchable(text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: T.searchPrompt)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onChange(of: query) { _, _ in applyFilter(debounce: true) }
        .onChange(of: onlyFavorites) { _, _ in applyFilter(debounce: false) }
        .onChange(of: onlyVideos) { _, _ in applyFilter(debounce: false) }
        .onChange(of: model.items) { _, _ in rebuild() }
        .task { rebuild() }
        .fullScreenCover(item: $viewing) { item in
            // The viewer is left to right on purpose. The app is RTL everywhere
            // else, and inside an RTL container SwiftUI mirrors offset(x:) and
            // the drag translation, so a photo moved against the finger.
            AssetViewerView(model: model, startItem: item, items: results)
                .environment(\.layoutDirection, .leftToRight)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }

    // MARK: - Chrome

    private var opening: some View {
        VStack(spacing: Theme.Space.s) {
            ProgressView()
            Text(T.opening).font(Theme.Text.footnote).foregroundStyle(Theme.inkTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 140)
    }

    /// The filters, the count and, until he types, what this screen can find.
    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                FilterChip(title: T.favorites, isOn: $onlyFavorites)
                FilterChip(title: T.videos, isOn: $onlyVideos)
                Spacer(minLength: 0)
                if !model.items.isEmpty && !indexing {
                    Text(T.albumCount(results.count))
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.inkTertiary)
                }
            }
            if tokens.isEmpty && !model.items.isEmpty {
                Text(T.searchHint)
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.xs)
        .background {
            ZStack(alignment: .bottom) {
                Rectangle().fill(Theme.canvasEdge)
                Rectangle().fill(Theme.hairline).frame(height: 0.7)
            }
        }
    }

    // MARK: - Filtering

    /// Indexing is one pass over the vault; filtering is a scan of the text it
    /// produced. Both run off the main thread, and a late answer from an older
    /// keystroke is thrown away instead of overwriting a newer one.
    private func rebuild() {
        let items = model.items
        // An import adds to a list that is already indexed: only the new items
        // are prepared, and the query that is on screen is re-applied to the
        // merged index straight away.
        let existing = entries
        indexing = existing.isEmpty
        DispatchQueue.global(qos: .userInitiated).async {
            let built = existing.isEmpty
                ? SearchIndex.build(from: items)
                : SearchIndex.merge(existing: existing, with: items)
            DispatchQueue.main.async {
                self.entries = built
                self.indexing = false
                self.applyFilter(debounce: false)
            }
        }
    }

    private func applyFilter(debounce: Bool) {
        generation += 1
        let mine = generation
        let tokens = SearchIndex.tokens(from: query)
        let favorites = onlyFavorites
        let videos = onlyVideos
        let snapshot = entries
        let work = {
            let matched = SearchIndex.filter(snapshot,
                                             tokens: tokens,
                                             onlyFavorites: favorites,
                                             onlyVideos: videos)
            DispatchQueue.main.async {
                guard mine == self.generation else { return }
                self.results = matched
            }
        }
        if debounce {
            DispatchQueue.global(qos: .userInitiated)
                .asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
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
            .padding(.vertical, 6)
            .frame(minHeight: 34)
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
