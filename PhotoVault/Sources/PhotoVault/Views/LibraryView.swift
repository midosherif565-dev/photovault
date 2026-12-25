import SwiftUI
import PhotosUI
import VaultCore

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Binding var showSettings: Bool

    @State private var picks: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var viewing: VaultItem?
    @Namespace private var zoom
    /// The month the grid is showing, driven by the section bands below.
    @State private var visibleMonth: Date?
    /// Where every visible cell sits, so a finger dragged across the grid can
    /// pick up the cells it passes without a gesture per cell.
    @State private var cellFrames: [UUID: CGRect] = [:]
    /// The drag that selects ignores the cell it started on: the tap already
    /// handled it, and touching it again deselected it at once.
    @State private var dragSelectArmed = false

    private static let topID = "library-top"
    private static let gridSpace = "library-grid"

    private var isRegularWidth: Bool { sizeClass == .regular }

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
                                .background(
                                    GeometryReader { proxy in
                                        Color.clear.preference(
                                            key: MonthAnchorKey.self,
                                            value: [section.id: proxy.frame(in: .named(Self.gridSpace)).minY]
                                        )
                                    }
                                )
                        }
                    }
                }
                .coordinateSpace(name: Self.gridSpace)
                // The grid knows its own geometry, so the prefetch window is arithmetic
        // on the scroll offset instead of a GeometryReader in every cell.
        .onScrollGeometryChange(for: Range<Int>.self) { geometry in
            let width = max(1, geometry.containerSize.width)
            let side = (width - ThumbnailGrid.gap * 3) / 4 + ThumbnailGrid.gap
            let firstRow = Int(max(0, geometry.contentOffset.y) / side)
            let visibleRows = Int(geometry.containerSize.height / side) + 1
            return (firstRow - 2 * visibleRows)..<(firstRow + 3 * visibleRows)
        } action: { _, rows in
            let perRow = ThumbnailGrid.columnCount(regular: isRegularWidth)
            let lower = max(0, rows.lowerBound * perRow)
            let upper = min(model.items.count, rows.upperBound * perRow)
            guard lower < upper else { return }
            model.thumbnails.prefetch(Array(model.items[lower..<upper].map(\.id)))
        }
        .onPreferenceChange(MonthAnchorKey.self) { anchors in
                    updateVisibleMonth(anchors)
                }
                .padding(.bottom, Theme.Space.bottomBarInset)
                .id(Self.topID)
            }
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            monthLabel
        }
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
        // Drag a photo, a film or a whole selection out of Files or Photos and
        // drop it on the grid: the same import path, no share extension.
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            Theme.Haptics.success()
            Task { await model.handleIncoming(urls: urls) }
            return true
        }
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
        .fullScreenCover(item: $viewing, onDismiss: { Theme.Haptics.close() }) { item in
            // The viewer is left to right on purpose. The app is RTL everywhere
            // else, and inside an RTL container SwiftUI mirrors offset(x:) and
            // the drag translation, so a photo moved against the finger.
            AssetViewerView(model: model, startItem: item, items: model.items)
                .environment(\.layoutDirection, .leftToRight)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }

    /// Where the grid is in time. It crossfades over 0.18s and changes only
    /// when the month under the top of the grid changes.
    private var monthLabel: some View {
        HStack(alignment: .firstTextBaseline) {
            if let month = visibleMonth ?? model.sections.first?.id {
                Text(Format.monthTitle(month))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.18), value: visibleMonth)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The band that has most recently passed the top of the grid is the month
    /// the user is looking at.
    private func updateVisibleMonth(_ anchors: [Date: CGFloat]) {
        guard !anchors.isEmpty else { return }
        let passed = anchors.filter { $0.value <= 8 }
        let chosen = passed.max(by: { $0.value < $1.value })?.key
            ?? anchors.min(by: { $0.value < $1.value })?.key
        if let chosen, chosen != visibleMonth { visibleMonth = chosen }
    }

    // MARK: - Grid

    private func grid(for section: MonthSection) -> some View {
        LazyVGrid(columns: ThumbnailGrid.columns(regular: isRegularWidth), spacing: ThumbnailGrid.gap) {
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
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: CellFrameKey.self,
                                           value: [item.id: proxy.frame(in: .named(Self.gridSpace))])
                })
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
        .onPreferenceChange(CellFrameKey.self) { frames in
            cellFrames = frames
        }
        // Dragging across the grid picks up every cell the finger crosses. It
        // only ever acts in selection mode, so a scroll is untouched.
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.gridSpace))
                .onChanged { value in
                    guard selecting else { return }
                    if !dragSelectArmed {
                        dragSelectArmed = true
                        return
                    }
                    guard let hit = cellFrames.first(where: { $0.value.contains(value.location) })?.key else { return }
                    if !selection.contains(hit) {
                        selection.insert(hit)
                        Theme.Haptics.selection()
                    }
                }
                .onEnded { _ in
                    dragSelectArmed = false
                }
        )
    }

    private func tapped(_ item: VaultItem) {
        if selecting {
            Theme.Haptics.selection()
            Theme.Haptics.tap()
            if selection.contains(item.id) {
                selection.remove(item.id)
            } else {
                selection.insert(item.id)
            }
        } else {
            // The soft impact the eye already feels when a photo leaves the grid.
            Theme.Haptics.open()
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

/// Where every visible cell sits in the grid, for the drag that selects across
/// several photos at once.
private struct CellFrameKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Where each month's band sits in the grid, so the label above the grid can
/// say which month is under the top of it.
private struct MonthAnchorKey: PreferenceKey {
    static let defaultValue: [Date: CGFloat] = [:]

    static func reduce(value: inout [Date: CGFloat], nextValue: () -> [Date: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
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
