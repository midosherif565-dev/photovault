import Foundation

/// The switches in Settings. Deleting the original after import is off unless
/// it was turned on: an import that goes wrong must never be the reason a photo
/// is gone from the library.
public final class VaultSettings {
    public enum Key {
        public static let deleteOriginalsAfterImport = "vault.deleteOriginalsAfterImport"
        public static let autoLockSeconds = "vault.autoLockSeconds"
        public static let biometricsEnabled = "vault.biometricsEnabled"
    }

    public static let defaultAutoLockSeconds: TimeInterval = 60

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var deleteOriginalsAfterImport: Bool {
        get { defaults.bool(forKey: Key.deleteOriginalsAfterImport) }
        set { defaults.set(newValue, forKey: Key.deleteOriginalsAfterImport) }
    }

    public var autoLockSeconds: TimeInterval {
        get {
            if defaults.object(forKey: Key.autoLockSeconds) == nil {
                return VaultSettings.defaultAutoLockSeconds
            }
            return defaults.double(forKey: Key.autoLockSeconds)
        }
        set { defaults.set(newValue, forKey: Key.autoLockSeconds) }
    }

    public var biometricsEnabled: Bool {
        get { defaults.bool(forKey: Key.biometricsEnabled) }
        set { defaults.set(newValue, forKey: Key.biometricsEnabled) }
    }
}
