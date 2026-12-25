import SwiftUI
import VaultCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var showChangePasscode = false

    private var autoLockTitle: String {
        switch Int(model.autoLockSeconds) {
        case 0: return T.immediately
        case 30: return T.thirtySeconds
        case 60: return T.oneMinute
        case 300: return T.fiveMinutes
        default: return T.oneMinute
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    identityCard
                    securityCard
                    importCard
                    storageCard
                    PrimaryButton(title: T.lockNow, symbol: "lock.fill") {
                        model.lockNow()
                        dismiss()
                    }
                    .padding(.top, Theme.Space.xs)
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
            .sheet(isPresented: $showChangePasscode) {
                ChangePasscodeView(model: model)
            }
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
        return "الإصدار \(version) (\(build))"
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
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.7)
                )
        )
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
                          title: T.biometrics,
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

            MenuRow(symbol: "clock", title: T.autoLock, value: autoLockTitle) {
                ForEach([0, 30, 60, 300], id: \.self) { seconds in
                    Button(autoLockTitle(for: seconds)) {
                        model.autoLockSeconds = TimeInterval(seconds)
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.7)
                )
        )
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
                .accessibilityHint("لما تشغّله، الصورة الأصلية بتتمسح من Photos بعد ما تتحفظ مشفرة.")

            Text(T.deleteOriginalsNote)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.m)
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.7)
                )
        )
    }

    private var storageCard: some View {
        VStack(spacing: 0) {
            SectionLabel(text: T.storage)
                .padding(.horizontal, Theme.Space.m)
                .padding(.top, Theme.Space.m)
                .padding(.bottom, Theme.Space.xs)

            StatRow(symbol: "photo.on.rectangle",
                    title: T.itemsLabel,
                    value: "\(model.items.count)")
            Hairline(inset: 54)
            StatRow(symbol: "internaldrive",
                    title: "\(T.usedLabel) (مع المحذوف)",
                    value: Format.bytes(model.storageBytes))

            Text("الصور هنا جوه التطبيق بس، ومفيش نسخة تانية منها. لو التطبيق اتشال، الصور تروح معاه.")
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkSecondary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)

            Button {
                Task { await model.exportAllToLibrary() }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    Text(model.exportProgress.map { "بيتصدّر \($0.done) من \($0.total)" }
                         ?? "صدّر الكل لـ Photos (\(model.items.count))")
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
            .accessibilityLabel("صدّر كل الصور لـ Photos")

            Hairline(inset: 54)

            Button {
                Task { await model.makeBackupFolder() }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    Text(model.backupProgress ? "بنجهّز النسخة…" : "اعمل نسخة احتياطية مشفرة")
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
            .accessibilityLabel("اعمل نسخة احتياطية مشفرة")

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
                    Text("احفظ النسخة في Files")
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, Theme.Space.m)
                }
            }

            Text("النسخة دي مشفرة، ومش بتتفتح غير بالباسكود. سيبها في مكان آمن.")
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkTertiary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.m)
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.7)
                )
        )
    }

    private func autoLockTitle(for seconds: Int) -> String {
        switch seconds {
        case 0: return T.immediately
        case 30: return T.thirtySeconds
        case 60: return T.oneMinute
        case 300: return T.fiveMinutes
        default: return T.oneMinute
        }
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
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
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
            Spacer(minLength: 0)
            Text(value)
                .font(Theme.Text.mono)
                .foregroundStyle(Theme.inkSecondary)
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: 54)
    }
}
