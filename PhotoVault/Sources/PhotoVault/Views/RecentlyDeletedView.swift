import SwiftUI
import VaultCore

struct RecentlyDeletedView: View {
    @ObservedObject var model: AppModel

    /// One dialog, one state: two confirmationDialog modifiers on one view
    /// meant SwiftUI kept whichever it liked and the other never showed.
    private enum PurgePrompt: Equatable {
        case all
        case one(UUID)
    }
    @State private var purgePrompt: PurgePrompt?
    @State private var viewing: VaultItem?
    @Namespace private var zoom


    var body: some View {
        ScrollView {
            if model.deletedItems.isEmpty {
                EmptyState(symbol: "trash",
                           title: T.deletedEmptyTitle,
                           message: T.deletedEmpty)
            } else {
                // A LazyVGrid inside a plain VStack inside a ScrollView is not
                // lazy: the stack asks the grid for its full height, so every
                // cell is built at once and every thumbnail is decrypted at once.
                LazyVStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(T.deletedNote)
                        .font(Theme.Text.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .padding(.horizontal, Theme.Space.m)
                        .padding(.top, Theme.Space.xs)

                    LazyVGrid(columns: ThumbnailGrid.columns, spacing: ThumbnailGrid.gap) {
                        ForEach(model.deletedItems) { item in
                            Button {
                                Theme.Haptics.press()
                                viewing = item
                            } label: {
                                VStack(spacing: 4) {
                                    AssetCell(item: item, loader: model.thumbnails)
                                    Text(daysLeft(item))
                                        .font(Theme.Text.caption)
                                        .foregroundStyle(Theme.inkTertiary)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .matchedTransitionSource(id: item.id, in: zoom)
                            .accessibilityLabel("\(item.originalFilename)، \(daysLeft(item))")
                            .contextMenu {
                                Button {
                                    viewing = item
                                } label: {
                                    Label(T.openItem, systemImage: "eye")
                                }
                                Button {
                                    model.restore(item.id)
                                    Theme.Haptics.success()
                                } label: {
                                    Label(T.restore, systemImage: "arrow.uturn.backward")
                                }
                                Button(role: .destructive) {
                                    purgePrompt = .one(item.id)
                                } label: {
                                    Label(T.purgeNow, systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, Theme.Space.bottomBarInset)
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle(T.recentlyDeleted)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(T.removeAll) { purgePrompt = .all }
                    .font(Theme.Text.label)
                    .foregroundStyle(model.deletedItems.isEmpty ? Theme.inkTertiary : Theme.danger)
                    .disabled(model.deletedItems.isEmpty)
            }
        }
        .confirmationDialog(purgePrompt == .all ? T.deleteAllTitle : T.purgeForeverTitle,
                            isPresented: Binding(get: { purgePrompt != nil },
                                                 set: { if !$0 { purgePrompt = nil } }),
                            titleVisibility: .visible,
                            presenting: purgePrompt) { prompt in
            if prompt == .all {
                Button(T.deleteForever, role: .destructive) {
                    model.purgeAllDeleted()
                    Theme.Haptics.warning()
                    purgePrompt = nil
                }
            } else if case .one(let id) = prompt {
                Button(T.deleteForever, role: .destructive) {
                    model.purge(id)
                    Theme.Haptics.warning()
                    purgePrompt = nil
                }
            }
            Button(T.cancel, role: .cancel) { purgePrompt = nil }
        } message: { prompt in
            if prompt == .all {
                Text(T.deleteAllBody)
            } else {
                Text(T.purgeForeverBody)
            }
        }
        .fullScreenCover(item: $viewing) { item in
            AssetViewerView(model: model, startItem: item, items: model.deletedItems)
                .environment(\.layoutDirection, .leftToRight)
                .navigationTransition(.zoom(sourceID: item.id, in: zoom))
        }
    }

    private func daysLeft(_ item: VaultItem) -> String {
        guard let deletedAt = item.deletedAt else { return "" }
        let elapsed = Date().timeIntervalSince(deletedAt)
        let days = max(0, 30 - Int(elapsed / 86_400))
        return T.daysLeft(days)
    }
}
