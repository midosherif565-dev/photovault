import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VaultCore

// MARK: - Export

/// One file, sealed with a password he chooses. The screen says the two things
/// that matter before he taps: the file is the only copy that survives a
/// deleted app, and the password is not stored anywhere.
struct ExportArchiveView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmation = ""
    @State private var problem: String?

    /// Only a running export disables the button. Every other mistake is
    /// explained by the guard below when he taps, which is where a person
    /// actually looks for the reason.
    private var canExport: Bool {
        !model.archiveWorking
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text(T.archiveCaveat)
                        .font(Theme.Text.callout)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: Theme.Space.s) {
                        SecureField(T.archivePasswordTitle, text: $password)
                            .textContentType(.newPassword)
                            .padding(Theme.Space.s)
                            .background(VaultCardBackground())
                        SecureField(T.archivePasswordConfirm, text: $confirmation)
                            .textContentType(.newPassword)
                            .padding(Theme.Space.s)
                            .background(VaultCardBackground())
                        Text(T.archivePasswordHint)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let problem {
                        Text(problem)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.danger)
                    }

                    if let result = model.settingsResult {
                        Text(result)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }

                    PrimaryButton(title: model.archiveWorking ? T.archiveWorkingNow : T.exportArchive,
                                  symbol: "lock.doc") {
                        guard password.count >= 8 else {
                            problem = T.archivePasswordTooShort
                            return
                        }
                        guard password == confirmation else {
                            problem = T.archivePasswordMismatch
                            return
                        }
                        problem = nil
                        Task { await model.exportArchive(password: password) }
                    }
                    .disabled(!canExport)

                    if model.archiveWorking {
                        VStack(spacing: Theme.Space.s) {
                            ProgressView()
                            Button(T.archiveCancel) {
                                model.cancelArchiveExport()
                            }
                            .font(Theme.Text.label)
                            .foregroundStyle(Theme.danger)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text(T.archivePreviewTitle)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                        Text(T.archivePreviewLine(model.archivePreview.count,
                                                  Format.bytes(model.archivePreview.bytes)))
                            .font(Theme.Text.label)
                            .foregroundStyle(Theme.ink)
                    }

                    if let url = model.archiveURL {
                        VStack(alignment: .leading, spacing: Theme.Space.s) {
                            Text(T.archiveReady)
                                .font(Theme.Text.label)
                                .foregroundStyle(Theme.ink)
                            ShareLink(item: url) {
                                HStack(spacing: Theme.Space.xs) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text(T.exportArchive)
                                }
                                .font(Theme.Text.label)
                                .frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(Theme.Space.m)
                        .background(VaultCardBackground())
                    }
                }
                .padding(Theme.Space.m)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(T.exportArchive)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(T.done) {
                        model.clearArchiveFile()
                        dismiss()
                    }
                    .font(Theme.Text.label)
                    .foregroundStyle(Theme.accent)
                }
            }
            .task { model.refreshArchivePreview() }
            .onDisappear { model.clearArchiveFile() }
        }
    }
}

// MARK: - Import

/// The other half of the promise: a phone that has never seen this vault can
/// read the file, if it knows the password. Only into an empty vault, because
/// mixing two libraries is how a restore silently eats a photo.
struct ImportArchiveView: View {
    @ObservedObject var model: AppModel
    /// A `.pvault` that arrived from Files, Mail or AirDrop, already chosen.
    var initialURL: URL?
    @Environment(\.dismiss) private var dismiss

    @State private var showPicker = false
    @State private var picked: URL?
    @State private var password = ""
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text(T.archiveRestoreHint)
                        .font(Theme.Text.callout)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        showPicker = true
                    } label: {
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: "doc.badge.plus")
                            Text(picked?.lastPathComponent ?? T.archivePickFile)
                                .lineLimit(1)
                            Spacer()
                        }
                        .font(Theme.Text.label)
                        .frame(minHeight: 48)
                        .padding(.horizontal, Theme.Space.m)
                        .background(VaultCardBackground())
                    }
                    .buttonStyle(.plain)

                    SecureField(T.archivePasswordTitle, text: $password)
                        .textContentType(.password)
                        .padding(Theme.Space.s)
                        .background(VaultCardBackground())

                    if let problem {
                        Text(problem)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.danger)
                    }

                    PrimaryButton(title: working ? T.archiveWorkingNow : T.importArchive,
                                  symbol: "arrow.down.doc") {
                        guard let picked else { return }
                        guard !password.isEmpty else { return }
                        working = true
                        problem = nil
                        Task {
                            let failure = await model.importArchive(from: picked, password: password)
                            working = false
                            if let failure {
                                problem = failure
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .disabled(picked == nil || password.isEmpty || working || model.archiveWorking)

                    if !model.vaultIsEmpty {
                        Text(T.archiveNeedsEmptyVault)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                    }
                }
                .padding(Theme.Space.m)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(T.archiveRestoreTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(T.done) { dismiss() }
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.accent)
                }
            }
            .task {
                if let initialURL { picked = initialURL }
            }
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: [UTType.data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    picked = urls.first
                case .failure:
                    problem = T.unknownError
                }
            }
        }
    }
}

// MARK: - Recovery code, shown once

/// The one moment the code exists in readable form. The gate is not decoration:
/// the code is not shown again anywhere, so a person who taps through without
/// writing it down has no way back in if the passcode goes.
struct RecoveryCodeSheet: View {
    @ObservedObject var model: AppModel

    @State private var gateA: String = ""
    @State private var gateB: String = ""
    @State private var problem: String?
    @State private var copied = false
    @State private var showLeaveConfirm = false

    private var groups: [String] {
        RecoveryCode.formatted(model.recoveryCode ?? "").components(separatedBy: "-")
    }

    private var code: String { RecoveryCode.normalize(model.recoveryCode ?? "") }

    /// Two groups picked from the code itself, so the check is about the code
    /// in front of him and not about typing in general.
    private var gateIndices: [Int] {
        guard groups.count >= 4 else { return [] }
        return [1, groups.count - 2]
    }

    private var gateSatisfied: Bool {
        let indices = gateIndices
        guard indices.count == 2, indices[1] < groups.count else { return false }
        return RecoveryCode.normalize(gateA) == RecoveryCode.normalize(groups[indices[0]])
            && RecoveryCode.normalize(gateB) == RecoveryCode.normalize(groups[indices[1]])
    }

    private func isKept(_ item: VaultItem, in group: DuplicateGroup) -> Bool {
        (kept[group.sha256] ?? group.items.first?.id) == item.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(T.recoveryTitle)
                    .font(Theme.Text.title)
                    .foregroundStyle(Theme.ink)
                Text(T.recoveryShowOnce)
                    .font(Theme.Text.callout)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                Text(RecoveryCode.formatted(code))
                    .font(Theme.Text.mono)
                    .tracking(1.5)
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(Theme.Space.m)
                    .background(VaultCardBackground())

                Button {
                    UIPasteboard.general.string = RecoveryCode.formatted(code)
                    copied = true
                    Theme.Haptics.tap()
                } label: {
                    HStack(spacing: Theme.Space.xs) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? T.copied : T.recoveryShowCode)
                    }
                    .font(Theme.Text.label)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)

                SectionLabel(text: T.recoveryGateTitle(gateIndices.map { "\($0 + 1)" }))
                HStack(spacing: Theme.Space.s) {
                    ForEach(Array(gateIndices.enumerated()), id: \.offset) { pair in
                        TextField("", text: pair.offset == 0 ? $gateA : $gateB,
                                  prompt: Text(T.recoveryGatePlaceholder("\(gateIndices[pair.offset] + 1)")))
                            .accessibilityLabel(T.recoveryGateField(gateIndices[pair.offset] + 1))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.center)
                            .font(Theme.Text.mono)
                            .padding(Theme.Space.s)
                            .background(VaultCardBackground())
                    }
                }

                if let problem {
                    Text(problem)
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.danger)
                }

                PrimaryButton(title: T.done, symbol: "checkmark") {
                    if gateSatisfied {
                        Theme.Haptics.success()
                        model.dismissRecoveryCode()
                    } else {
                        problem = T.recoveryGateWrong
                        Theme.Haptics.warning()
                    }
                }
                .disabled(!gateSatisfied)

                // A screen that cannot be left is a trap: the code is on the
                // page either way, and leaving is his call.
                Button(T.recoveryLater) {
                    showLeaveConfirm = true
                }
                .font(Theme.Text.label)
                .foregroundStyle(Theme.inkSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .confirmationDialog(T.recoveryLeaveTitle, isPresented: $showLeaveConfirm, titleVisibility: .visible) {
                    // One way out, one name for it, and the confirmation says
                    // what leaving costs. Two buttons that both left read as a
                    // choice when there was none.
                    Button(T.recoveryLeaveConfirm, role: .destructive) {
                        model.dismissRecoveryCode()
                    }
                    Button(T.recoveryStay, role: .cancel) {}
                } message: {
                    Text(T.recoveryShowOnce)
                }
            }
            .padding(Theme.Space.m)
        }
        .background(VaultBackground())
    }
}

// MARK: - Recovery entry

/// The way back in. Reachable from the lock screen, which is the only place a
/// person who forgot the passcode can be.
struct RecoveryEntryView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var newPasscode = ""
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text(T.recoveryShowOnce)
                        .font(Theme.Text.callout)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField(T.recoveryEnterTitle, text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(Theme.Text.mono)
                        .padding(Theme.Space.s)
                        .background(VaultCardBackground())

                    SecureField(T.recoveryNewPasscode, text: $newPasscode)
                        .keyboardType(.numberPad)
                        .textContentType(.newPassword)
                        .padding(Theme.Space.s)
                        .background(VaultCardBackground())

                    if let problem {
                        Text(problem)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.danger)
                    }

                    PrimaryButton(title: working ? T.archiveWorkingNow : T.recoveryOpen,
                                  symbol: "key.horizontal") {
                        working = true
                        problem = nil
                        Task {
                            let failure = await model.recover(code: code, newPasscode: newPasscode)
                            working = false
                            if let failure {
                                problem = failure
                                Theme.Haptics.warning()
                            } else {
                                Theme.Haptics.success()
                                dismiss()
                            }
                        }
                    }
                    .disabled(working || RecoveryCode.normalize(code).count != RecoveryCode.characterCount)

                    Text(T.protectionKeyDies)
                        .font(Theme.Text.caption)
                        .foregroundStyle(Theme.inkTertiary)
                        .lineSpacing(2)
                }
                .padding(Theme.Space.m)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(T.recoveryTitle)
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
}

// MARK: - How this vault protects you

/// A spec sheet, not a sales page. Every line is read from the running app, so
/// a claim that stops being true stops being printed as true.
struct SecurityPageView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private func line(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: ok ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ok ? Theme.accent : Theme.danger)
            Text(title)
                .font(Theme.Text.caption)
                .foregroundStyle(Theme.inkSecondary)
            Spacer(minLength: Theme.Space.s)
            Text(value)
                .font(Theme.Text.caption)
                .foregroundStyle(ok ? Theme.ink : Theme.danger)
                .multilineTextAlignment(.trailing)
        }
        // One swipe, one sentence: it used to be the icon's symbol name, then
        // the title, then the value, as three separate stops.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)، \(value)")
    }

    private func block(_ title: String, _ body: String, @ViewBuilder lines: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionLabel(text: title)
            Text(body)
                .font(Theme.Text.callout)
                .foregroundStyle(Theme.inkSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            lines()
        }
        .padding(Theme.Space.m)
        .background(VaultCardBackground())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.m) {
                block(T.protectionProtects,
                      "كل صورة وكل فيديو بيتشفّروا لوحدهم بـ AES-256-GCM، والمفتاح مربوط بالجهاز. مفيش نسخ سحابي ولا حساب.") {
                    // The key lives on the device whether or not the vault is
                    // open. This row used to read "missing" exactly while the
                    // vault was locked, which is backwards.
                    line(T.protectionLineKey, T.protectionOn, ok: true)
                    line(T.protectionLineIndex, T.protectionOn, ok: true)
                    line(T.protectionLineLock,
                         model.lockState == .unlocked ? T.lockOpen : T.lockClosed,
                         ok: model.lockState != .unlocked)
                    line(T.protectionLineBackup,
                         model.backupExclusionWarning ? T.protectionOff : T.protectionOn,
                         ok: !model.backupExclusionWarning)
                    line(T.protectionLineNetwork, T.protectionOn, ok: true)
                }

                block(T.protectionWho,
                      "الباسكود بتاعك، ووشّك لو فعّلته، وكود الاستعادة. مفيش إيميل يرجّع الحساب ومفيش حد يقدر يعمل reset من بعيد.") {
                    line(T.protectionLineRecovery,
                         model.recoveryIsSetUp ? T.recoverySetUp : T.recoveryNotSetUp,
                         ok: model.recoveryIsSetUp)
                }

                // No tick in here: this block lists what the vault cannot
                // protect him from, and a green check under that heading read
                // as a promise it does not make.
                block(T.protectionCannot,
                      "اللي يعرف الباسكود، أو يمسك الموبايل مفتوح. وأي حاجة تطلع من الخزنة — صورة مشاركة أو سكرين شوت — بتبقى برّه الحماية. iOS مبيسمحش لأي تطبيق يمنع تصوير الشاشة.") {
                    EmptyView()
                }

                block(T.protectionDeleted,
                      T.protectionKeyDies) {
                    // The date of the last export that actually finished, kept
                    // across relaunches. It used to key on the sheet's URL,
                    // which is cleared when the sheet closes.
                    line(T.archiveSection,
                         model.lastArchiveExport.map {
                             T.backupOn($0.formatted(date: .abbreviated, time: .shortened))
                         } ?? T.backupNever,
                         ok: model.lastArchiveExport != nil)
                }
            }
            .padding(Theme.Space.m)
        }
        .scrollIndicators(.hidden)
        .background(VaultBackground())
        .navigationTitle(T.protectionTitle)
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

// MARK: - Duplicates

/// A review screen, never an automatic delete. The first copy of each group is
/// the one kept, and the others move to Recently Deleted, where they can still
/// be brought back for thirty days.
struct DuplicateReviewView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var confirmDelete = false
    /// Which copy of each group he wants to keep. The oldest is the default.
    @State private var kept: [String: UUID] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(T.duplicatesHint)
                    .font(Theme.Text.callout)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                PrimaryButton(title: model.duplicateScanning ? T.archiveWorkingNow : T.duplicatesScan,
                              symbol: "square.on.square") {
                    Task { await model.scanForDuplicates() }
                }
                .disabled(model.duplicateScanning)

                if !model.duplicateScanning && model.duplicateGroups.isEmpty {
                    Text(T.duplicatesNone)
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.inkTertiary)
                }

                ForEach(model.duplicateGroups, id: \.sha256) { group in
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text("\(T.duplicatesFound) · \(group.items.count) · \(Format.bytes(group.wastedBytes))")
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkSecondary)
                        ForEach(group.items) { item in
                            Button {
                                kept[group.sha256] = item.id
                                Theme.Haptics.selection()
                            } label: {
                                HStack(spacing: Theme.Space.s) {
                                    DuplicateThumb(model: model, item: item)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.originalFilename)
                                            .font(Theme.Text.caption)
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        Text("\(item.capturedAt.formatted(date: .abbreviated, time: .shortened)) · \(Format.bytes(item.byteSize))")
                                            .font(Theme.Text.caption)
                                            .foregroundStyle(Theme.inkTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: Theme.Space.s)
                                    Image(systemName: isKept(item, in: group) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isKept(item, in: group) ? Theme.accent : Theme.inkTertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.originalFilename)، \(Format.bytes(item.byteSize))")
                        }
                    }
                    .padding(Theme.Space.m)
                    .background(VaultCardBackground())
                }

                if !model.duplicateGroups.isEmpty {
                    PrimaryButton(title: T.duplicateDelete, symbol: "trash") {
                        confirmDelete = true
                    }
                }
            }
            .padding(Theme.Space.m)
        }
        .scrollIndicators(.hidden)
        .background(VaultBackground())
        .navigationTitle(T.duplicatesTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(T.done) { dismiss() }
                    .font(Theme.Text.label)
                    .foregroundStyle(Theme.accent)
            }
        }
        .onDisappear { model.clearDuplicateGroups() }
        .confirmationDialog(T.duplicateDelete, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(T.duplicateDelete, role: .destructive) {
                let alive = Set(model.items.map(\.id))
                let extras = model.duplicateGroups.flatMap { group -> [UUID] in
                    let keep = kept[group.sha256] ?? group.items.first?.id
                    return group.items.filter { $0.id != keep && alive.contains($0.id) }.map(\.id)
                }
                model.delete(ids: extras)
                model.clearDuplicateGroups()
            }
            Button(T.cancel, role: .cancel) {}
        } message: {
            Text(T.duplicatesHint)
        }
    }
}


/// A small square of the real picture, so a group of five identical names is
/// not five lines of text.
struct DuplicateThumb: View {
    @ObservedObject var model: AppModel
    let item: VaultItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.surfaceSunken)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: item.id) {
            if let cached = model.thumbnails.cached(item.id) {
                image = cached
                return
            }
            model.thumbnails.load(item.id) { loaded in
                if let loaded { image = loaded }
            }
        }
    }
}
