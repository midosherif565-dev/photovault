import SwiftUI
import VaultCore

/// The numbers here are read from the files: what the photos add up to, what
/// they occupy once sealed, and the difference, which is what the format costs.
struct StorageBreakdownView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var report: StorageReport?
    @State private var failed = false

    private func line(_ title: String, _ value: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text(title)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkSecondary)
            Spacer(minLength: Theme.Space.s)
            Text(value)
                .font(Theme.Text.mono)
                .foregroundStyle(Theme.ink)
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionLabel(text: title)
            content()
        }
        .padding(Theme.Space.m)
        .background(VaultCardBackground())
    }

    private func load() async {
        let loaded = await model.storageReport()
        report = loaded
        failed = (loaded == nil)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.m) {
                if let report {
                    card(T.storageTitle) {
                        line(T.storageTotal, Format.bytes(Int(report.totalOnDiskBytes)))
                        line(T.storagePlain, Format.bytes(Int(report.plaintextBytes)))
                        line(T.storageOverhead, Format.bytes(Int(report.overheadBytes)))
                        line(T.storageThumbs, Format.bytes(Int(report.thumbnailBytes)))
                        line(T.storageIndex, Format.bytes(Int(report.indexBytes)))
                        Text(T.storageOverheadNote)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    card(T.storageByKind) {
                        ForEach(report.byKind, id: \.kind) { bucket in
                            line(bucket.kind == .video ? T.videos : T.photos,
                                 "\(bucket.count) · \(Format.bytes(Int(bucket.plaintextBytes)))")
                        }
                    }

                    card(T.storageByMonth) {
                        ForEach(report.byMonth.prefix(12), id: \.month) { bucket in
                            line(Format.monthTitle(bucket.month),
                                 "\(bucket.count) · \(Format.bytes(Int(bucket.plaintextBytes)))")
                        }
                    }

                    card(T.storageLargest) {
                        ForEach(report.largest) { item in
                            HStack(spacing: Theme.Space.s) {
                                Image(systemName: item.kind == .video ? "video" : "photo")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.inkTertiary)
                                Text(item.originalFilename)
                                    .font(Theme.Text.caption)
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: Theme.Space.s)
                                Text(Format.bytes(item.byteSize))
                                    .font(Theme.Text.caption)
                                    .foregroundStyle(Theme.inkSecondary)
                            }
                        }
                    }
                } else if failed {
                    VStack(spacing: Theme.Space.s) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.inkTertiary)
                        Text(T.storageFailed)
                            .font(Theme.Text.callout)
                            .foregroundStyle(Theme.inkSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(T.tryAgain) {
                            failed = false
                            Task { await load() }
                        }
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                        .padding(.top, Theme.Space.xs)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.Space.xl)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Space.xl)
                }
            }
            .padding(Theme.Space.m)
        }
        .scrollIndicators(.hidden)
        .background(VaultBackground())
        .navigationTitle(T.storageTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(T.done) { dismiss() }
                    .font(Theme.Text.label)
                    .foregroundStyle(Theme.accent)
            }
        }
        .task { await load() }
    }
}
