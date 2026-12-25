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

    @State private var query = ""
    @State private var onlyFavorites = false
    @State private var onlyVideos = false
    @State private var viewing: VaultItem?
    @State private var keyboardUp = false
    @State private var entries: [SearchEntry] = []
    @State private var results: [VaultItem] = []
    @State private var indexing = true
    @State private var generation = 0
    @Namespace private var zoom

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gridGap),
                                       count: 3)

    private var tokens: [String] { SearchIndex.tokens(from: query) }
    private var narrowed: Bool { !tokens.isEmpty || onlyFavorites || onlyVideos }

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
                LazyVGrid(columns: Self.columns, spacing: Theme.Space.gridGap) {
                    ForEach(results) { item in
                        Button {
                            viewing = item
                        } label: {
                            AssetCell(item: item, loader: model.thumbnails)
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .matchedTransitionSource(id: item.id, in: zoom)
                        // The viewer is the system one now, so it has no
                        // buttons of ours in it: favourite and delete live
                        // here, the same as the library grid.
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
                CircleIconButton(symbol: "gearshape", size: 34) {
                    showSettings = true
                }
                .accessibilityLabel(T.settings)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model)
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
            // QuickLook brings the zoom, the player and the paging, so
            // the cover hands it the strip and the page it opened on.
            SystemViewer(model: model, startItem: item, items: results)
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
        indexing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let built = SearchIndex.build(from: items)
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
