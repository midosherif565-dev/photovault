import SwiftUI
import VaultCore

struct PasscodeSetupView: View {
    @ObservedObject var model: AppModel

    @State private var first = ""
    @State private var entry = ""
    @State private var message: String?
    @State private var confirming = false
    @State private var attempts: CGFloat = 0

    private var digits: Int { PasscodeRule.requiredDigits }

    var body: some View {
        ZStack {
            LockBackdrop()

            VStack(spacing: 0) {
                Spacer(minLength: Theme.Space.l)
                seal
                steps
                heading
                Spacer(minLength: Theme.Space.l)
                PasscodePad(count: entry.count,
                            length: digits,
                            onDigit: append,
                            onDelete: deleteLast)
                messageLine
                Spacer(minLength: Theme.Space.s)
            }
            .padding(.horizontal, Theme.Space.xl)
            .modifier(ShakeEffect(animatableData: attempts))
        }
        .onAppear { Theme.Haptics.prepare() }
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
        Text(message ?? " ")
            .font(Theme.Text.footnote)
            .foregroundStyle(Theme.danger)
            .multilineTextAlignment(.center)
            .frame(height: 22)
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
        if !confirming {
            first = entry
            entry = ""
            message = nil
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
        Task { @MainActor in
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
