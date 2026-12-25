import Foundation
import SwiftUI
import AppIntents
import WidgetKit

/// The lock, reachable from outside the app without a shared container.
///
/// A free signed build cannot rely on an App Group, so nothing is shared
/// between processes. Instead the intent runs in the app's own process: it
/// asks the running model to lock, and it leaves a flag in the app's own
/// defaults so a lock requested while the app was suspended is honoured the
/// moment it comes back.
enum LockBridge {
    static let requestedKey = "photovault.lock.requested"
    /// Set by AppModel as soon as it exists.
    static var lock: (() -> Void)?

    static func requestLock() {
        UserDefaults.standard.set(true, forKey: requestedKey)
        lock?()
    }

    static func consumeRequest() -> Bool {
        let requested = UserDefaults.standard.bool(forKey: requestedKey)
        if requested { UserDefaults.standard.removeObject(forKey: requestedKey) }
        return requested
    }
}

struct LockNowIntent: AppIntent {
    static var title: LocalizedStringResource = "اقفل الخزنة"
    static var description = IntentDescription("بيقفل الخزنة على طول من غير ما تفتح التطبيق.")
    /// Locking is the point of the shortcut: bringing the app forward to do it
    /// would show the library to whoever is holding the phone.
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { LockBridge.requestLock() }
        return .result()
    }
}

struct PhotoVaultShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LockNowIntent(),
                    phrases: ["اقفل \(.applicationName)", "Lock \(.applicationName)"],
                    shortTitle: "اقفل الخزنة",
                    systemImageName: "lock.fill")
    }
}

/// The Control Center button. Same intent, so the two entry points can never
/// disagree about what locking means.
@available(iOS 18.0, *)
struct LockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.mohamed.photovault.lock") {
            ControlWidgetButton(action: LockNowIntent()) {
                Label("اقفل الخزنة", systemImage: "lock.fill")
            }
        }
        .displayName("اقفل الخزنة")
        .description("بيقفل خزنة الصور.")
    }
}
