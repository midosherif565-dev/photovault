import SwiftUI
import VaultCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var showChangePasscode = false
    @State private var showExportArchive = false
    @State private var showImportArchive = false
    @State private var showProtection = false
    @State private var showDuplicates = false
    @State private var showStorageBreakdown = false
    @State private var showManual = false
    @State private var showActivity = false

    private var autoLockTitle: String {
        switch Int(model.autoLockSeconds) {
        case 0: return T.immediately
        case 30: return T.thirtySeconds
        case 60: return T.oneMinute
        case 300: return T.fiveMinutes
        case 900: return T.fifteenMinutes
        default: return T.oneMinute
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    if model.keyMismatch {
                        WarningBanner(text: T.keyMismatchBanner)
                    }
                    if model.backupExclusionWarning {
                        WarningBanner(text: T.backupExclusionBanner)
                    }
                    identityCard
                    securityCard
                    importCard
                    archiveCard
                    storageCard
                    PrimaryButton(title: T.lockNow, symbol: "lock.fill") {
                        model.lockNow()
                        dismiss()
                    }
                    .padding(.top, Theme.Space.xs)
                    ActionRow(symbol: "clock.arrow.circlepath", title: T.activityTitle) {
                        showActivity = true
                    }
                    .background(VaultCardBackground())

                    ActionRow(symbol: "book", title: T.manual) {
                        showManual = true
                    }
                    .background(VaultCardBackground())

                    Text(T.settingsFooter)
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.inkTertiary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .padding(.horizontal, Theme.Space.m)
                        .padding(.top, Theme.Space.xs)
                }
                .padding(.horizontal, Theme.Space.m)
                .padding(.top, Theme.Space.xs)
                .padding(.bottom, Theme.Space.xl)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(T.settings)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(T.done) { dismiss() }
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                }
            }
            .onAppear { model.settingsResult = nil }
            .sheet(isPresented: $showChangePasscode) {
                ChangePasscodeView(model: model)
            }
            .sheet(isPresented: $showExportArchive) {
                ExportArchiveView(model: model)
            }
            .sheet(isPresented: $showImportArchive) {
                ImportArchiveView(model: model)
            }
            .sheet(isPresented: $showProtection) {
                NavigationStack { SecurityPageView(model: model) }
            }
            .sheet(isPresented: $showDuplicates) {
                NavigationStack { DuplicateReviewView(model: model) }
            }
            .sheet(isPresented: $showStorageBreakdown) {
                NavigationStack { StorageBreakdownView(model: model) }
            }
            .sheet(isPresented: $showManual) {
                ManualView()
            }
            .sheet(isPresented: $showActivity) {
                NavigationStack { ActivityLogView(model: model) }
            }
            .onAppear { model.refreshRecoveryStatus() }
            .alert(T.errorTitle,
                   isPresented: Binding(get: { settingsError != nil },
                                      set: { if !$0 { settingsError = nil } })) {
                Button(T.ok) { settingsError = nil }
            } message: {
                Text(settingsError ?? T.unknownError)
            }
        }
    }

    // MARK: - Cards

    /// Read straight from the bundle: with a free Apple ID the app stops opening
    /// about a week after signing, and knowing which build is on the phone is
    /// the first thing anyone asks when that happens.
    private var buildLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(T.versionLabel) \(version) (\(build))"
    }

    private var identityCard: some View {
        HStack(spacing: Theme.Space.m) {
            ZStack {
                Circle().fill(Theme.accentWash).frame(width: 46, height: 46)
                Circle().strokeBorder(Theme.accentHairline, lineWidth: 0.8).frame(width: 46, height: 46)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(T.appName)
                    .font(Theme.Text.headline)
                    .foregroundStyle(Theme.ink)
                Text(T.appTagline)
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkSecondary)
                Text(buildLabel)
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.m)
        .background(VaultCardBackground())
    }

    private var securityCard: some View {
        VStack(spacing: 0) {
            SectionLabel(text: T.security)
                .padding(.horizontal, Theme.Space.m)
                .padding(.top, Theme.Space.m)
                .padding(.bottom, Theme.Space.xs)

            ActionRow(symbol: "key", title: T.changePasscode) {
                showChangePasscode = true
            }

            Hairline(inset: 54)

            if model.biometricsAvailable {
                ToggleRow(symbol: "faceid",
                          title: T.biometricsSetting(model.biometricsKind),
                          isOn: Binding(get: { model.biometricsEnabled },
                                        set: { value in
                                            Task {
                                                if let reason = await model.setBiometrics(value) {
                                                    settingsError = reason
                                                }
                                            }
                                        }))
                Hairline(inset: 54)
            }

            ToggleRow(symbol: "hand.tap",
                      title: T.haptics,
                      isOn: Binding(get: { Theme.Haptics.enabled },
                                    set: { Theme.Haptics.enabled = $0 }))
            Hairline(inset: 54)

            VStack(alignment: .leading, spacing: 6) {
                Text(T.backupExclusionNote)
                Text(T.captureNote)
            }
            .font(Theme.Text.caption)
            .foregroundStyle(Theme.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.Space.m)
            .padding(.bottom, Theme.Space.s)

            MenuRow(symbol: "clock", title: T.autoLock, value: autoLockTitle) {
                ForEach([0, 30, 60, 300, 900], id: \.self) { seconds in
                    Button(autoLockTitle(for: seconds)) {
                        model.autoLockSeconds = TimeInterval(seconds)
                    }
                }
            }
        }
        .background(VaultCardBackground())
    }

    /// The copy that survives the app being deleted, the phone being replaced
    /// and the Apple ID changing: one sealed file, and the code that gets him
    /// back into a vault whose passcode he forgot.
    private var archiveCard: some View {
        VStack(spacing: 0) {
            SectionLabel(text: T.archiveSection)
                .padding(.horizontal, Theme.Space.m)
                .padding(.top, Theme.Space.m)
                .padding(.bottom, Theme.Space.xs)

            ActionRow(symbol: "lock.doc", title: T.exportArchive) {
                showExportArchive = true
            }

            Hairline(inset: 54)

            ActionRow(symbol: "arrow.down.doc", title: T.importArchive) {
                showImportArchive = true
            }

            Hairline(inset: 54)

            ActionRow(symbol: "shield.lefthalf.filled", title: T.protectionTitle) {
                showProtection = true
            }

            Hairline(inset: 54)

            ActionRow(symbol: "square.on.square", title: T.duplicatesTitle) {
                showDuplicates = true
            }

            Text(T.archiveCaveat)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
        }
        .background(VaultCardBackground())
    }

    /// The library's alert sits on MainTabView, which this sheet covers, so a
    /// refused permission or a failed save was invisible until the sheet closed.
    @State private var settingsError: String?

    private var importCard: some View {
        VStack(spacing: 0) {
            SectionLabel(text: T.importSection)
                .padding(.horizontal, Theme.Space.m)
                .padding(.top, Theme.Space.m)
                .padding(.bottom, Theme.Space.xs)

            ToggleRow(symbol: "square.and.arrow.down",
                      title: T.deleteOriginals,
                      isOn: Binding(get: { model.deleteOriginalsAfterImport },
                                    set: { value in
                                        Task {
                                            if let reason = await model.setDeleteOriginals(value) {
                                                settingsError = reason
                                            }
                                        }
                                    }))
                .accessibilityLabel(T.deleteOriginals)
                .accessibilityHint(T.deleteOriginalsHint)

            Text(T.deleteOriginalsNote)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.m)
        }
        .background(VaultCardBackground())
    }

    private var storageCard: some View {
        VStack(spacing: 0) {
            // A ViewBuilder takes ten children, not fifteen. These rows are
            // grouped so each stack stays well inside that.
            Group {
                SectionLabel(text: T.storage)
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.top, Theme.Space.m)
                    .padding(.bottom, Theme.Space.xs)

                StatRow(symbol: "photo.on.rectangle",
                        title: T.itemsLabel,
                        value: "\(model.items.count)")
                Hairline(inset: 54)
                StatRow(symbol: "photo",
                        title: T.photosBytes,
                        value: Format.bytes(model.photoBytes))
            }
            Group {
                Hairline(inset: 54)
                StatRow(symbol: "video",
                        title: T.videosBytes,
                        value: Format.bytes(model.videoBytes))
                Hairline(inset: 54)
                StatRow(symbol: "internaldrive",
                        title: T.usedWithDeleted,
                        value: Format.bytes(model.storageBytes))
                Hairline(inset: 54)
                ActionRow(symbol: "chart.pie", title: T.storageTitle) {
                    showStorageBreakdown = true
                }
                Hairline(inset: 54)
                ActionRow(symbol: model.rehearsalRunning ? "hourglass" : "arrow.triangle.2.circlepath",
                          title: model.rehearsalRunning ? T.archiveWorkingNow : T.rehearsal,
                          isEnabled: !model.rehearsalRunning && !model.vaultCheckRunning) {
                    Task { await model.rehearseRestore() }
                }
                Hairline(inset: 54)
                ActionRow(symbol: model.vaultCheckRunning ? "hourglass" : "checkmark.shield",
                          title: model.vaultCheckRunning ? T.archiveWorkingNow : T.vaultCheck,
                          isEnabled: !model.vaultCheckRunning && !model.rehearsalRunning) {
                    Task { await model.checkVault() }
                }
            }

            Text(T.storageOnlyHere)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkSecondary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)

            Group {
            Button {
                Task { await model.exportAllToLibrary() }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    Text(model.exportProgress.map { T.exportingProgress($0.done, $0.total) }
                         ?? T.exportAllLabel(model.items.count))
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                    Spacer()
                    if model.exportProgress != nil {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(minHeight: 44)
                .padding(.horizontal, Theme.Space.m)
            }
            .buttonStyle(.plain)
            .disabled(model.items.isEmpty || model.isBusy)
            .accessibilityLabel(T.exportAllHint)

            Hairline(inset: 54)

            Button {
                Task { await model.makeBackupFolder() }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    Text(model.backupProgress ? T.makingBackup : T.makeBackup)
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                    Spacer()
                    if model.backupProgress {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(minHeight: 44)
                .padding(.horizontal, Theme.Space.m)
            }
            .buttonStyle(.plain)
            .disabled(model.backupProgress)
            .accessibilityLabel(T.makeBackup)
            }

            if let result = model.settingsResult {
                Text(result)
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.bottom, Theme.Space.xs)
            }

            if let backup = model.backupURL {
                ShareLink(item: backup) {
                    Text(T.saveBackupToFiles)
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, Theme.Space.m)
                }
            }

            Text(T.backupNote)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.m)
        }
        .background(VaultCardBackground())
    }

    private func autoLockTitle(for seconds: Int) -> String {
        switch seconds {
        case 0: return T.immediately
        case 30: return T.thirtySeconds
        case 60: return T.oneMinute
        case 300: return T.fiveMinutes
        case 900: return T.fifteenMinutes
        default: return T.oneMinute
        }
    }
}

/// The one card surface every settings card shares.
struct VaultCardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            .fill(Theme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.7)
            )
    }
}

/// A warning that must be seen, not a passing notice: wrong key, or the
/// "keep out of backup" flag refused. Styled like the danger wash so it
/// reads as a state, not a toast.
struct WarningBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.danger)
            Text(text)
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.m)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.dangerWash)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.danger.opacity(0.35), lineWidth: 0.7)
                )
        )
    }
}

// MARK: - Rows

struct RowIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.accent)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accentWash))
    }
}

struct ActionRow: View {
    let symbol: String
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button {
            Theme.Haptics.tap()
            action()
        } label: {
            HStack(spacing: Theme.Space.s) {
                RowIcon(symbol: symbol)
                Text(title)
                    .font(Theme.Text.body)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, Theme.Space.m)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
    }
}

struct ToggleRow: View {
    let symbol: String
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            RowIcon(symbol: symbol)
            Text(title)
                .font(Theme.Text.body)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
                // The switch had no name of its own: VoiceOver read "switch,
                // on" and nothing else.
                .accessibilityLabel(title)
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: 54)
    }
}

struct MenuRow<Content: View>: View {
    let symbol: String
    let title: String
    let value: String
    @ViewBuilder var menu: Content

    var body: some View {
        Menu {
            menu
        } label: {
            HStack(spacing: Theme.Space.s) {
                RowIcon(symbol: symbol)
                Text(title)
                    .font(Theme.Text.body)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                Text(value)
                    .font(Theme.Text.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, Theme.Space.m)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
    }
}

struct StatRow: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            RowIcon(symbol: symbol)
            Text(title)
                .font(Theme.Text.body)
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Text(value)
                .font(Theme.Text.mono)
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: 54)
    }
}
