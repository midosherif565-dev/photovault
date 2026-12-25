import SwiftUI
import Combine
import VaultCore

struct LockView: View {
    @ObservedObject var model: AppModel

    @State private var entry = ""
    @State private var message: String?
    @State private var attempts: CGFloat = 0
    @State private var lockoutUntil: Date?
    /// An open is running: the pad is disabled and the line says so.
    @State private var checking = false
    @State private var now = Date()
    @State private var breathing = false
    @State private var showForgot = false
    @State private var showRecovery = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedOut: Bool {
        guard let until = lockoutUntil else { return false }
        return now < until
    }

    var body: some View {
        ZStack {
            LockBackdrop()

            Group {
                // At the accessibility text sizes the pad plus its messages are
                // taller than the screen, and nothing here could scroll.
                if typeSize.isAccessibilitySize {
                    ScrollView { pad }
                } else {
                    pad
                }
            }
        }
        .onAppear {
            model.refreshRecoveryStatus()
            withAnimation(Theme.Motion.breathe) { breathing = true }
            // A wait that was still running when the app was killed has to be
            // back on screen, or the pad spends eight digits before the
            // countdown appears.
            lockoutUntil = model.lockoutUntil
            if model.biometricsEnabled {
                Task { await model.unlockWithBiometrics() }
            }
        }
        .onReceive(Self.ticker) { value in
            now = value
            if let until = lockoutUntil, value >= until {
                lockoutUntil = nil
                message = nil
            }
        }
    }

    // MARK: - Pieces

    private var pad: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.Space.l)
            // The seal is decoration; at the big sizes the room it takes is the
            // room the message line needs.
            if !typeSize.isAccessibilitySize { seal }
            heading
            Spacer(minLength: Theme.Space.xl)
            PasscodePad(count: entry.count,
                        length: PasscodeRule.requiredDigits,
                        isEnabled: !lockedOut && !model.isOpening && !checking,
                        onDigit: append,
                        onDelete: deleteLast)
            // The pad keeps its size and the flexible spacers give way
            // around it, so it cannot shrink under the message line. Inside
            // the scroll view it needs a real height: a GeometryReader there
            // collapses to ten points and maxHeight only clips.
            .layoutPriority(1)
            .frame(height: typeSize.isAccessibilitySize ? 420 : nil)
            .frame(maxHeight: typeSize.isAccessibilitySize ? nil : 420)
            messageLine
            biometricsButton
            forgotButton
            Spacer(minLength: Theme.Space.s)
        }
        .padding(.horizontal, Theme.Space.xl)
        .modifier(ShakeEffect(animatableData: attempts))
        // The dot row only said "3 من 8 أرقام" when he went looking for it.
        .onChange(of: entry.count) { _, count in
            AccessibilityNotification.Announcement(
                T.digitsProgress(count, PasscodeRule.requiredDigits)).post()
        }
    }

    private var seal: some View {
        ZStack {
            Circle()
                .fill(Theme.accentWash)
                .frame(width: 108, height: 108)
                .blur(radius: 18)
                .scaleEffect(breathing ? 1.06 : 0.94)

            Circle()
                .strokeBorder(Theme.accentHairline, lineWidth: 0.8)
                .frame(width: 96, height: 96)

            Image(systemName: "lock.fill")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(Theme.accent)
        }
        .frame(height: 112)
        .accessibilityHidden(true)
    }

    private var heading: some View {
        VStack(spacing: 6) {
            Text(T.appName)
                .font(Theme.Text.wordmark)
                .foregroundStyle(Theme.ink)
            Capsule()
                .fill(Theme.accentHairline)
                .frame(width: 26, height: 2)
                .padding(.vertical, 2)
            Text(T.lockSubtitle)
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.inkSecondary)
        }
        .padding(.top, Theme.Space.l)
    }

    private var messageLine: some View {
        Group {
            if checking || model.isOpening {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text(checking ? T.checkingPasscode : T.biometricsOpening(model.biometricsKind))
                        .font(Theme.Text.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                }
            } else if lockedOut, let until = lockoutUntil {
                Text(T.waitSeconds(max(1, Int(until.timeIntervalSince(now).rounded(.up)))))
                    .font(Theme.Text.footnote)
                    .foregroundStyle(Theme.danger)
            } else if let message {
                Text(message)
                    .font(Theme.Text.footnote)
                    .foregroundStyle(Theme.danger)
            } else if let modelMessage = model.lockMessage {
                // Face ID failures used to be written to errorMessage, which
                // only the library can show, so they were silent here and then
                // appeared as an alert after the vault opened.
                Text(modelMessage)
                    .font(Theme.Text.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(" ")
                    .font(Theme.Text.footnote)
            }
        }
        .frame(minHeight: 22)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, Theme.Space.m)
        .animation(Theme.Motion.soft, value: message)
    }

    /// There is no recovery path and the screen used to say nothing about it.
    private var forgotButton: some View {
        Button {
            // The recovery code comes first: it is the path that keeps the
            // photos. Moving the vault aside is the last resort, and only for a
            // phone with no code on it.
            if model.recoveryIsSetUp {
                showRecovery = true
            } else {
                showForgot = true
            }
        } label: {
            Text(T.forgotPasscode)
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showRecovery) {
            RecoveryEntryView(model: model)
        }
        .resetVaultConfirm(
            isPresented: $showForgot,
            message: T.forgotMessage
        ) {
            Task {
                do {
                    try await model.abandonVault()
                } catch {
                    message = T.resetFailed
                }
            }
        }
    }

    @ViewBuilder
    private var biometricsButton: some View {
        if model.biometricsEnabled {
            Button {
                Theme.Haptics.tap()
                Task { await model.unlockWithBiometrics() }
            } label: {
                HStack(spacing: Theme.Space.xs) {
                    Image(systemName: "faceid")
                        .font(.system(size: 16, weight: .regular))
                    Text(T.biometricsTitle(model.biometricsKind))
                        .font(Theme.Text.label)
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.xs)
                .frame(minHeight: 44)
                .background(Capsule().fill(Theme.accentWash))
                .overlay(Capsule().strokeBorder(Theme.accentHairline, lineWidth: 0.7))
            }
            .buttonStyle(PressableStyle())
            .padding(.top, Theme.Space.l)
        } else {
            Color.clear.frame(height: 44).padding(.top, Theme.Space.l)
        }
    }

    // MARK: - Entry

    private func append(_ digit: String) {
        guard !lockedOut, entry.count < PasscodeRule.requiredDigits else { return }
        entry += digit
        if entry.count == PasscodeRule.requiredDigits {
            submit()
        }
    }

    private func deleteLast() {
        guard !entry.isEmpty else { return }
        entry.removeLast()
    }

    private func submit() {
        let entered = entry
        entry = ""
        // Two PBKDF2 runs stand between the eighth digit and the grid. Without
        // a busy state the screen simply froze and he could not tell whether the
        // digits had landed.
        checking = true
        Task { @MainActor in
            let result = await model.unlock(passcode: entered)
            checking = false
            switch result {
            case .success:
                message = nil
                Theme.Haptics.success()
            case .wrongPasscode(let remaining):
                let text = "\(T.wrongPasscode). \(T.triesLeft(remaining))"
                message = text
                AccessibilityNotification.Announcement(text).post()
                reject()
            case .lockedOut(let until):
                lockoutUntil = until
                now = Date()
                message = nil
                AccessibilityNotification.Announcement(T.keypadClosedHint(Biometrics.label)).post()
                reject()
            case .notConfigured:
                message = T.notConfigured
                reject()
            case .unavailable:
                message = T.startupHint
                reject()
            }
        }
    }

    private func reject() {
        Theme.Haptics.failure()
        withAnimation(.linear(duration: 0.42)) { attempts += 1 }
    }
}

/// A deeper canvas for the lock screen: ink at the top, one wide gold bloom,
/// and nothing that looks like content underneath.
struct LockBackdrop: View {
    var body: some View {
        ZStack {
            Theme.canvas
            LinearGradient(colors: [Theme.canvasEdge, Theme.canvas, Theme.canvas],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            RadialGradient(colors: [Theme.accent.opacity(0.16), .clear],
                           center: .init(x: 0.5, y: 0.18),
                           startRadius: 0,
                           endRadius: 380)
                .blendMode(.plusLighter)
        }
        .ignoresSafeArea()
    }
}
