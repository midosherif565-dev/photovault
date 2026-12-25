import SwiftUI
import VaultCore

struct PasscodeSetupView: View {
    @ObservedObject var model: AppModel

    @State private var first = ""
    @State private var entry = ""
    @State private var message: String?
    @State private var confirming = false
    @State private var attempts: CGFloat = 0
    /// Two PBKDF2 runs stand between the last digit and the vault. Without this
    /// the pad stayed live, the dots stayed empty, and a second setPasscode
    /// could run on top of the first.
    @State private var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var digits: Int { PasscodeRule.requiredDigits }

    var body: some View {
        ZStack {
            LockBackdrop()

            Group {
                // At the accessibility text sizes the pad plus its messages are
                // taller than the screen, and nothing here could scroll. The
                // normal case is untouched: no scroll view, no change.
                if typeSize.isAccessibilitySize {
                    ScrollView { column }
                } else {
                    column
                }
            }
        }
        .onAppear { Theme.Haptics.prepare() }
    }

    private var column: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.Space.l)
            // The seal is decoration; at the big sizes the room it takes is the
            // room the pad and the message need.
            if !typeSize.isAccessibilitySize { seal }
            steps
            heading
            Spacer(minLength: Theme.Space.l)
            PasscodePad(count: entry.count,
                        length: digits,
                        isEnabled: !busy,
                        onDigit: append,
                        onDelete: deleteLast)
            .layoutPriority(1)
            .frame(height: typeSize.isAccessibilitySize ? 420 : nil)
            .frame(maxHeight: typeSize.isAccessibilitySize ? nil : 420)
            messageLine
            Spacer(minLength: Theme.Space.s)
        }
        .padding(.horizontal, Theme.Space.xl)
        .modifier(ShakeEffect(animatableData: attempts))
    }

    private var seal: some View {
        ZStack {
            Circle()
                .fill(Theme.accentWash)
                .frame(width: 100, height: 100)
                .blur(radius: 16)
            Circle()
                .strokeBorder(Theme.accentHairline, lineWidth: 0.8)
                .frame(width: 88, height: 88)
            Image(systemName: confirming ? "checkmark.shield" : "lock.badge.clock")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.accent)
        }
        .frame(height: 104)
        .accessibilityHidden(true)
    }

    /// Two thin bars: which of the two steps is happening now.
    private var steps: some View {
        HStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { index in
                Capsule()
                    .fill(index <= (confirming ? 1 : 0) ? Theme.accent : Theme.hairline)
                    .frame(width: 26, height: 2.5)
            }
        }
        .padding(.top, Theme.Space.l)
        .animation(Theme.Motion.soft, value: confirming)
    }

    private var heading: some View {
        VStack(spacing: Theme.Space.xs) {
            Text(confirming ? T.confirmPasscode : T.choosePasscode(digits))
                .font(Theme.Text.title)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            if !confirming {
                Text(T.setupSubtitle)
                    .font(Theme.Text.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .frame(maxWidth: 300)
            }
        }
        .padding(.top, Theme.Space.m)
    }

    private var messageLine: some View {
        Text(busy ? T.savingPasscode : (message ?? " "))
            .font(Theme.Text.footnote)
            .foregroundStyle(busy ? Theme.inkSecondary : Theme.danger)
            .multilineTextAlignment(.center)
            .frame(minHeight: 22)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Theme.Space.m)
            .animation(Theme.Motion.soft, value: message)
    }

    private func append(_ digit: String) {
        guard entry.count < digits else { return }
        entry += digit
        if entry.count == digits {
            advance()
        }
    }

    private func deleteLast() {
        guard !entry.isEmpty else { return }
        entry.removeLast()
    }

    private func advance() {
        guard !busy else { return }
        if !confirming {
            // Refused here, with a reason, before the second step: a pattern
            // like 12345678 is a valid code the core would accept, and asking
            // for it twice only made it feel chosen.
            if PasscodeRule.isBlockedPattern(entry) {
                // The dots stayed full under the message, so the pad looked
                // like it was still waiting for the same eight digits.
                entry = ""
                message = T.passcodeTooObvious
                AccessibilityNotification.Announcement(T.passcodeTooObvious).post()
                Theme.Haptics.failure()
                withAnimation(.linear(duration: 0.42)) { attempts += 1 }
                return
            }
            first = entry
            let strength = PasscodeRule.evaluate(entry)
            entry = ""
            message = strength < .fair ? T.passcodeWeakHint : nil
            confirming = true
            Theme.Haptics.tap()
            return
        }
        guard entry == first else {
            entry = ""
            first = ""
            confirming = false
            message = T.mismatch
            AccessibilityNotification.Announcement(T.mismatch).post()
            Theme.Haptics.failure()
            withAnimation(.linear(duration: 0.42)) { attempts += 1 }
            return
        }
        let chosen = entry
        entry = ""
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await model.setPasscode(chosen)
                message = nil
                Theme.Haptics.success()
            } catch {
                first = ""
                confirming = false
                message = T.passcodeRejected
                AccessibilityNotification.Announcement(T.passcodeRejected).post()
                Theme.Haptics.failure()
                withAnimation(.linear(duration: 0.42)) { attempts += 1 }
            }
        }
    }
}
