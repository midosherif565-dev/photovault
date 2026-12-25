import SwiftUI
import VaultCore

struct RecentlyDeletedView: View {
    @ObservedObject var model: AppModel

    @State private var confirmPurge = false
    @State private var pending: VaultItem?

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
                                pending = item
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
                            .accessibilityLabel("\(item.originalFilename)، \(daysLeft(item))")
                        }
                    }
                }
                .padding(.bottom, 116)
            }
        }
        .scrollIndicators(.hidden)
        .background(Theme.canvas)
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
                for item in model.deletedItems { model.purge(item.id) }
                Theme.Haptics.warning()
            }
            Button(T.cancel, role: .cancel) {}
        }
        .confirmationDialog(pending.map { Format.dayTitle($0.capturedAt) } ?? "",
                            isPresented: Binding(get: { pending != nil },
                                                 set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible,
                            presenting: pending) { item in
            Button(T.restore) {
                model.restore(item.id)
                Theme.Haptics.success()
                pending = nil
            }
            Button(T.purgeNow, role: .destructive) {
                model.purge(item.id)
                Theme.Haptics.warning()
                pending = nil
            }
            Button(T.cancel, role: .cancel) { pending = nil }
        }
    }

    private func daysLeft(_ item: VaultItem) -> String {
        guard let deletedAt = item.deletedAt else { return "" }
        let elapsed = Date().timeIntervalSince(deletedAt)
        let days = max(0, 30 - Int(elapsed / 86_400))
        return T.daysLeft(days)
    }
}
