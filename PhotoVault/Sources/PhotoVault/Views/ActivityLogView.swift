import SwiftUI
import VaultCore

/// What the vault did, and nothing about what is in it.
struct ActivityLogView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private func title(for kind: ActivityEntry.Kind) -> String {
        switch kind {
        case .importRun: return T.activityImport
        case .export: return T.activityExport
        case .restore: return T.activityRestore
        case .check: return T.activityCheck
        case .rehearsal: return T.rehearsal
        case .lock: return T.activityLock
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if model.activityEntries.isEmpty {
                    Text(T.activityEmpty)
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.inkTertiary)
                }
                ForEach(model.activityEntries) { entry in
                    HStack(spacing: Theme.Space.s) {
                        Text(title(for: entry.kind))
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: Theme.Space.s)
                        if entry.count > 0 {
                            Text("\(entry.count)")
                                .font(Theme.Text.mono)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        Text(Format.clock(entry.at.timeIntervalSince1970).isEmpty ? "" : entry.at.formatted(date: .abbreviated, time: .shortened))
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .padding(.vertical, 6)
                    Hairline(inset: 0)
                }
            }
            .padding(Theme.Space.m)
        }
        .scrollIndicators(.hidden)
        .background(VaultBackground())
        .navigationTitle(T.activityTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(T.done) { dismiss() }
                    .font(Theme.Text.label)
                    .foregroundStyle(Theme.accent)
            }
        }
    }
}
