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
        transparent.largeTitleTextAttributes = [.font: UIFont.systemFont(ofSize: 31, weight: .bold)]
        transparent.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]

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

    var body: some View {
        ZStack {
            VaultBackground()
            content
                .transition(.opacity)
            if scenePhase != .active {
                PrivacyScrimView()
                    .transition(.opacity)
            }
        }
        .animation(Theme.Motion.soft, value: scenePhase)
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhase(phase)
        }
        // Replaying a 40,000 item index and sweeping the recently deleted
        // happens here, off the main thread, once the lock screen is up.
        .task {
            Appearance.apply()
            Theme.Haptics.prepare()
            await model.bootstrap()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let failure = model.startupFailure {
            VStack(spacing: Theme.Space.s) {
                EmptyState(symbol: "lock.slash",
                           title: T.startupTitle,
                           message: T.startupHint)
                Text(failure)
                    .font(Theme.Text.caption)
                    .foregroundStyle(Theme.inkTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Space.xl)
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

/// Covers the app the moment it leaves the foreground, so the app switcher
/// shows a mark instead of a photo.
struct PrivacyScrimView: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            Rectangle()
                .fill(Theme.canvas.opacity(0.55))
                .ignoresSafeArea()
            VStack(spacing: Theme.Space.m) {
                ZStack {
                    Circle()
                        .strokeBorder(Theme.accentHairline, lineWidth: 0.8)
                        .frame(width: 78, height: 78)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.accent)
                }
                Text(T.appName)
                    .font(Theme.Text.wordmark)
                    .foregroundStyle(Theme.ink)
            }
        }
    }
}
