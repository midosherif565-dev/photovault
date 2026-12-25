import SwiftUI
import UIKit

@main
struct PhotoVaultApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environment(\.layoutDirection, .rightToLeft)
                .tint(Theme.accent)
        }
    }
}

/// The navigation bar is transparent until content scrolls under it, then it
/// blurs. Type is set here so every screen shares one large-title voice.
enum Appearance {
    static func apply() {
        let transparent = UINavigationBarAppearance()
        transparent.configureWithTransparentBackground()
        transparent.backgroundColor = .clear
        transparent.shadowColor = .clear
        transparent.largeTitleTextAttributes = [.font: UIFont.preferredFont(forTextStyle: .largeTitle)]
        transparent.titleTextAttributes = [.font: UIFont.preferredFont(forTextStyle: .headline)]

        let blurred = UINavigationBarAppearance()
        blurred.configureWithDefaultBackground()
        blurred.shadowColor = .clear
        blurred.largeTitleTextAttributes = transparent.largeTitleTextAttributes
        blurred.titleTextAttributes = transparent.titleTextAttributes

        let bar = UINavigationBar.appearance()
        bar.standardAppearance = blurred
        bar.compactAppearance = blurred
        bar.scrollEdgeAppearance = transparent
        bar.prefersLargeTitles = true
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var isCaptured = UIScreen.main.isCaptured
    @State private var showReset = false
    @AppStorage("photovault.tour.seen") private var tourSeen = false
    @State private var showManual = false

    var body: some View {
        ZStack {
            VaultBackground()
            content
            // Opaque, and drawn on the first frame: no transition and no
            // animation, because a fade leaves the photo visible in the
            // snapshot iOS takes for the app switcher.
            if scenePhase != .active || isCaptured {
                PrivacyScrimView(captured: isCaptured)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhase(phase)
            // A lock asked for from Control Center or Siri while the app was
            // suspended is honoured the moment it comes back.
            if phase == .active, LockBridge.consumeRequest() {
                model.lockNow()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            isCaptured = UIScreen.main.isCaptured
        }
        // Opening the vault waits for the lock: the index is not replayed and
        // nothing is decrypted while the lock screen is still up.
        .task {
            Appearance.apply()
            Theme.Haptics.prepare()
            await model.bootstrap()
        }
        // Anything the system opens with us: a photo from Files, a film from
        // AirDrop, or a `.pvault` from Mail.
        .sheet(isPresented: $showManual) {
            ManualView()
        }
        .onOpenURL { url in
            Task { await model.handleIncoming(urls: [url]) }
        }
        .sheet(isPresented: Binding(get: { model.pendingArchiveURL != nil },
                                    set: { if !$0 { model.clearPendingArchive() } })) {
            if let url = model.pendingArchiveURL {
                ImportArchiveView(model: model, initialURL: url)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { model.lockState == .unlocked && !tourSeen },
                                             set: { _ in })) {
            TourView(onFinish: { tourSeen = true }, onManual: { showManual = true })
        }
        .sheet(isPresented: Binding(get: { model.recoveryCode != nil },
                                    set: { if !$0 { model.dismissRecoveryCode() } })) {
            RecoveryCodeSheet(model: model)
        }
        .resetVaultConfirm(isPresented: $showReset) {
            Task {
                do {
                    try await model.abandonVault()
                } catch {
                    // The button used to do nothing at all when this failed.
                    model.reportStartupFailure(T.resetFailed)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let failure = model.startupFailure {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    EmptyState(symbol: "lock.slash",
                               title: T.startupTitle,
                               message: T.startupHint)
                    // The raw error used to be the headline under an Arabic
                    // title. Lead in Arabic; keep the exact text, behind a
                    // disclosure, for when it needs reading out.
                    Text(T.startupLead)
                        .font(Theme.Text.callout)
                        .foregroundStyle(Theme.inkSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Space.xl)
                    DisclosureGroup(T.startupDetail) {
                        Text(failure)
                            .font(Theme.Text.caption)
                            .foregroundStyle(Theme.inkTertiary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, Theme.Space.xs)
                    }
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(.horizontal, Theme.Space.xl)

                    Button {
                        model.clearStartupFailure()
                    } label: {
                        Text(T.tryAgain)
                            .font(Theme.Text.label)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal, Theme.Space.xl)

                    if let folder = model.vaultFolderURL {
                        ShareLink(item: folder) {
                            Text(T.exportEncrypted)
                                .font(Theme.Text.label)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .padding(.horizontal, Theme.Space.xl)
                    }

                    Button(role: .destructive) {
                        showReset = true
                    } label: {
                        Text(T.resetVault)
                            .font(Theme.Text.label)
                    }
                    .padding(.bottom, Theme.Space.xl)
                }
                .padding(.top, Theme.Space.xxl)
            }
        } else {
            switch model.lockState {
            case .needsPasscode:
                PasscodeSetupView(model: model)
            case .locked:
                LockView(model: model)
            case .unlocked:
                MainTabView(model: model)
            }
        }
    }
}

/// Covers the app whenever it is not in the foreground, and whenever the screen
/// is being recorded or mirrored, so neither the app switcher nor a recording
/// captures a photo or the keypad.
struct PrivacyScrimView: View {
    var captured: Bool = false

    var body: some View {
        ZStack {
            Theme.canvas
                .ignoresSafeArea()
            VStack(spacing: Theme.Space.m) {
                ZStack {
                    Circle()
                        .strokeBorder(Theme.accentHairline, lineWidth: 0.8)
                        .frame(width: 78, height: 78)
                    Image(systemName: captured ? "rectangle.dashed.badge.record" : "lock.shield.fill")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.accent)
                }
                Text(T.appName)
                    .font(Theme.Text.wordmark)
                    .foregroundStyle(Theme.ink)
                if captured {
                    Text(T.recordingCovers)
                        .font(Theme.Text.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Space.xl)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(captured ? T.coveredRecording : T.coveredLocked)
    }
}
