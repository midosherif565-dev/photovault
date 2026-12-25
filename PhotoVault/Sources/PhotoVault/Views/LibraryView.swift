import SwiftUI
import PhotosUI
import VaultCore

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool

    @State private var picks: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var viewing: VaultItem?
    @Namespace private var zoom

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gridGap),
                                       count: 3)
    private static let topID = "library-top"

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            if !model.isReady {
                VStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text(T.opening).font(Theme.Text.footnote).foregroundStyle(Theme.inkTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 140)
            } else if model.items.isEmpty {
                // Centred in the space that is left, instead of pinned to the
                // top with four hundred points of nothing under it.
                EmptyState(symbol: "photo.stack",
                           title: T.emptyTitle,
                           message: T.emptyBody,
                           actionTitle: T.emptyAction) {
                    showPicker = true
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            } else {
                LazyVStack(alignment: .leading, spacing: Theme.Space.m, pinnedViews: [.sectionHeaders]) {
                    ForEach(model.sections) { section in
                        Section {
                            grid(for: section)
                        } header: {
                            MonthHeader(month: section.id, count: section.items.count)
                        }
                    }
                }
                .padding(.bottom, Theme.Space.bottomBarInset)
                .id(Self.topID)
            }
        }
        .scrollIndicators(.hidden)
        .noticeInset(model)
        .onChange(of: model.scrollToTopToken) { _, _ in
            withAnimation(Theme.Motion.settle) {
                proxy.scrollTo(Self.topID, anchor: .top)
            }
        }
        }
        .navigationTitle(selecting ? T.selectedCount(selection.count) : T.library)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(selecting ? T.done : T.select) {
                    Theme.Haptics.tap()
                    withAnimation(Theme.Motion.soft) {
                        selecting.toggle()
                        if !selecting { selection.removeAll() }
                    }
                }
                .font(Theme.Text.label)
                .foregroundStyle(selecting ? Theme.accent : Theme.ink)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                CircleIconButton(symbol: "plus", size: 34, tint: Theme.accent, filled: true) {
                    showPicker = true
                }
                .accessibilityLabel(T.importPhotos)
                .disabled(model.isBusy)
                .opacity(model.isBusy ? 0.4 : 1)
                CircleIconButton(symbol: "gearshape", size: 34) {
                    showSettings = true
                }
                .accessibilityLabel(T.settingsHint)
            }
        }
        .overlay(alignment: .bottom) {
            if selecting {
                SelectionBar(count: selection.count,
                             canAct: !selection.isEmpty,
                             allFavorites: selectionIsAllFavorites,
                             onFavorite: favoriteSelection,
                             onDelete: deleteSelection)
                    .padding(.bottom, 92)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.settle, value: selecting)
        .photosPicker(isPresented: $showPicker,
                      selection: $picks,
                      maxSelectionCount: 200,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: picks) { _, newValue in
            guard !newValue.isEmpty else { return }
            let chosen = newValue
            picks = []
            Task { await model.handlePickedItems(chosen) }
        }
        .fullScreenCover(item: $viewing) { item in
            // The viewer is left to right on purpose. The app is RTL everywhere
            // else, and inside an RTL container SwiftUI mirrors offset(x:) and
            // the drag translation, so a photo moved against the finger.
            AssetViewerView(model: model, startItem: item, items: model.items)
                .environment(\.layoutDirection, .leftToRight)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }

    // MARK: - Grid

    private func grid(for section: MonthSection) -> some View {
        LazyVGrid(columns: Self.columns, spacing: Theme.Space.gridGap) {
            ForEach(section.items) { item in
                Button {
                    tapped(item)
                } label: {
                    AssetCell(item: item,
                              loader: model.thumbnails,
                              selected: selection.contains(item.id),
                              selecting: selecting)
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
    }

    private func tapped(_ item: VaultItem) {
        if selecting {
            Theme.Haptics.tap()
            if selection.contains(item.id) {
                selection.remove(item.id)
            } else {
                selection.insert(item.id)
            }
        } else {
            viewing = item
        }
    }

    // MARK: - Selection actions

    /// Every selected photo already a favourite means the heart is full and the
    /// tap takes them out; anything else adds the lot in one pass.
    private var selectionIsAllFavorites: Bool {
        let chosen = model.items.filter { selection.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
    }

    private func favoriteSelection() {
        model.setFavorite(!selectionIsAllFavorites, ids: Array(selection))
        Theme.Haptics.success()
        withAnimation(Theme.Motion.soft) {
            selection.removeAll()
            selecting = false
        }
    }

    private func deleteSelection() {
        model.delete(ids: Array(selection))
        Theme.Haptics.warning()
        withAnimation(Theme.Motion.soft) {
            selection.removeAll()
            selecting = false
        }
    }
}

/// The sticky month band: the month name carries the section, the year and the
/// count sit beside it, and a hairline closes it off from the photos above.
struct MonthHeader: View {
    let month: Date
    let count: Int

    /// Scaled rather than fixed: at the larger text sizes the month band was
    /// the one line on the screen that did not grow.
    @ScaledMetric(relativeTo: .title3) private var monthSize: CGFloat = 21

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Text(Format.monthName(month))
                .font(.system(size: monthSize, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(Format.year(month))
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.inkTertiary)
            Spacer(minLength: Theme.Space.xs)
            Text(T.albumCount(count))
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.top, Theme.Space.s)
        .padding(.bottom, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .bottom) {
                // Opaque: at 0.55 the photos ran straight through the band and
                // the month name was hard to read.
                Rectangle().fill(Theme.canvasEdge)
                Rectangle().fill(Theme.hairline).frame(height: 0.7)
            }
        }
    }
}

/// The action pill that appears while items are selected. It floats over the
/// grid and the tab bar, so it never pushes the photos around.
struct SelectionBar: View {
    let count: Int
    let canAct: Bool
    var allFavorites: Bool = false
    let onFavorite: () -> Void
    let onDelete: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Button(action: onFavorite) {
                Image(systemName: allFavorites ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(canAct ? Theme.accent : Theme.inkTertiary)
            }
            .buttonStyle(PressableStyle())
            .disabled(!canAct)
            .accessibilityLabel(allFavorites ? T.unfavorite : T.addFavorite)

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 0.7, height: 24)

            Button { confirmDelete = true } label: {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(canAct ? Theme.danger : Theme.inkTertiary)
            }
            .buttonStyle(PressableStyle())
            .disabled(!canAct)
            .accessibilityLabel(T.deleteSelected)
            .confirmationDialog(T.deleteCountTitle(count),
                                isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button(T.delete, role: .destructive) { onDelete() }
                Button(T.cancel, role: .cancel) {}
            } message: {
                Text(T.selectionDeleteNote)
            }

            Spacer(minLength: Theme.Space.xs)

            Text(T.selectedCount(count))
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .padding(.horizontal, Theme.Space.s)
        }
        .padding(.horizontal, Theme.Space.xs)
        .frame(minHeight: 54)
        .frame(maxWidth: 300)
        .background(GlassPill())
    }
}
