import SwiftUI
import VaultCore

struct RecentlyDeletedView: View {
    @ObservedObject var model: AppModel

    @State private var confirmPurge = false
    @State private var pendingPurge: VaultItem?
    @State private var viewing: VaultItem?
    @Namespace private var zoom

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.gridGap),
                                       count: 3)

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

                    LazyVGrid(columns: Self.columns, spacing: Theme.Space.gridGap) {
                        ForEach(model.deletedItems) { item in
                            Button {
                                Theme.Haptics.tap()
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
                                    pendingPurge = item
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
                Button(T.removeAll) { confirmPurge = true }
                    .font(Theme.Text.label)
                    .foregroundStyle(model.deletedItems.isEmpty ? Theme.inkTertiary : Theme.danger)
                    .disabled(model.deletedItems.isEmpty)
            }
        }
        .confirmationDialog(T.deleteAllTitle,
                            isPresented: $confirmPurge,
                            titleVisibility: .visible) {
            Button(T.deleteForever, role: .destructive) {
                model.purgeAllDeleted()
                Theme.Haptics.warning()
            }
            Button(T.cancel, role: .cancel) {}
        }
        .confirmationDialog(T.purgeForeverTitle,
                            isPresented: Binding(get: { pendingPurge != nil },
                                                 set: { if !$0 { pendingPurge = nil } }),
                            titleVisibility: .visible) {
            Button(T.deleteForever, role: .destructive) {
                if let item = pendingPurge {
                    model.purge(item.id)
                    Theme.Haptics.warning()
                }
                pendingPurge = nil
            }
            Button(T.cancel, role: .cancel) { pendingPurge = nil }
        } message: {
            Text(T.purgeForeverBody)
        }
        .fullScreenCover(item: $viewing) { item in
            // QuickLook brings the zoom, the player and the paging, so the
            // cover hands it the strip and the page it opened on.
            SystemViewer(model: model, startItem: item, items: model.deletedItems)
        }
    }

    private func daysLeft(_ item: VaultItem) -> String {
        guard let deletedAt = item.deletedAt else { return "" }
        let elapsed = Date().timeIntervalSince(deletedAt)
        let days = max(0, 30 - Int(elapsed / 86_400))
        return T.daysLeft(days)
    }
}
