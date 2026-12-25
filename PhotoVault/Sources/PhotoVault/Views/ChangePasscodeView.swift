import SwiftUI
import VaultCore

/// Changing the passcode runs through the same pad as setting one, in three
/// steps: the old code, the new one, then the new one again.
struct ChangePasscodeView: View {
    enum Step { case current, fresh, confirm }

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .current
    @State private var entry = ""
    @State private var current = ""
    @State private var fresh = ""
    @State private var message: String?
    @State private var attempts: CGFloat = 0
    @State private var busy = false
    /// The change is confirmed once, after the new code has been typed twice.
    @State private var confirmChange = false
    @State private var pendingCurrent = ""
    @State private var pendingNew = ""

    private var digits: Int { PasscodeRule.requiredDigits }

    private var title: String {
        switch step {
        case .current: return T.currentPasscode
        case .fresh: return T.newPasscode
        case .confirm: return T.repeatPasscode
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LockBackdrop()
                VStack(spacing: 0) {
                    Spacer(minLength: Theme.Space.l)
                    steps
                    Text(title)
                        .font(Theme.Text.title)
                        .foregroundStyle(Theme.ink)
                        .padding(.top, Theme.Space.m)
                    Spacer(minLength: Theme.Space.l)
                    PasscodePad(count: entry.count,
                                length: digits,
                                isEnabled: !busy,
                                onDigit: append,
                                onDelete: deleteLast)
                    .layoutPriority(1)
                    .frame(maxHeight: 420)
                    Text(busy ? T.changingPasscode : (message ?? " "))
                        .font(Theme.Text.footnote)
                        .foregroundStyle(busy ? Theme.inkSecondary : Theme.danger)
                        .frame(minHeight: 22)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Theme.Space.m)
                    Spacer(minLength: Theme.Space.s)
                }
                .padding(.horizontal, Theme.Space.xl)
                .modifier(ShakeEffect(animatableData: attempts))
            }
            .navigationTitle(T.changePasscode)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(T.changePasscodeQuestion,
                                isPresented: $confirmChange,
                                titleVisibility: .visible) {
                Button(T.changeIt) { commit() }
                Button(T.cancel, role: .cancel) {
                    reset(to: .current)
                    message = nil
                }
            } message: {
                Text(T.newPasscodeFromNow)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(T.cancel) { dismiss() }
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
        }
    }

    private var steps: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index <= stepIndex ? Theme.accent : Theme.hairline)
                    .frame(width: 22, height: 2.5)
            }
        }
        .animation(Theme.Motion.soft, value: step)
    }

    private var stepIndex: Int {
        switch step {
        case .current: return 0
        case .fresh: return 1
        case .confirm: return 2
        }
    }

    private func append(_ digit: String) {
        guard entry.count < digits else { return }
        entry += digit
        if entry.count == digits { advance() }
    }

    private func deleteLast() {
        guard !entry.isEmpty else { return }
        entry.removeLast()
    }

    private func advance() {
        guard !busy else { return }
        switch step {
        case .current:
            current = entry
            entry = ""
            message = nil
            step = .fresh
            Theme.Haptics.tap()
        case .fresh:
            if PasscodeRule.isBlockedPattern(entry) {
                entry = ""
                message = T.passcodeTooObvious
                AccessibilityNotification.Announcement(T.passcodeTooObvious).post()
                Theme.Haptics.failure()
                withAnimation(.linear(duration: 0.42)) { attempts += 1 }
                return
            }
            fresh = entry
            entry = ""
            message = PasscodeRule.evaluate(fresh) < .fair ? T.passcodeWeakHint : nil
            step = .confirm
            Theme.Haptics.tap()
        case .confirm:
            guard entry == fresh else {
                reset(to: .fresh)
                message = T.newMismatch
                AccessibilityNotification.Announcement(T.newMismatch).post()
                Theme.Haptics.failure()
                withAnimation(.linear(duration: 0.42)) { attempts += 1 }
                return
            }
            pendingCurrent = current
            pendingNew = fresh
            entry = ""
            confirmChange = true
        }
    }

    private func commit() {
        let old = pendingCurrent
        let updated = pendingNew
        guard !updated.isEmpty else { return }
        entry = ""
        busy = true
        Task { @MainActor in
                defer { busy = false }
                do {
                    try await model.changePasscode(current: old, new: updated)
                    model.settingsResult = T.passcodeChanged
                    Theme.Haptics.success()
                    dismiss()
                } catch LockError.wrongCurrentPasscode {
                    reset(to: .current)
                    message = T.wrongCurrent
                    AccessibilityNotification.Announcement(T.wrongCurrent).post()
                    Theme.Haptics.failure()
                    withAnimation(.linear(duration: 0.42)) { attempts += 1 }
                } catch LockError.lockedOut {
                    reset(to: .current)
                    message = T.keypadLockedHint
                    AccessibilityNotification.Announcement(message ?? "").post()
                    Theme.Haptics.failure()
                } catch {
                    // Anything else is not a wrong passcode, and saying so sent
                    // him round the loop with the right code in his hand.
                    reset(to: .current)
                    message = T.changeFailedOldWorks
                    AccessibilityNotification.Announcement(message ?? "").post()
                    Theme.Haptics.failure()
                }
            }
    }

    private func reset(to step: Step) {
        entry = ""
        fresh = ""
        if step == .current { current = "" }
        self.step = step
    }
}
