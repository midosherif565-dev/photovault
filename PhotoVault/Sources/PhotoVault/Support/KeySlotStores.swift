import Foundation
import Security
import VaultCore

/// The 32 byte pepper and the device secret, both in the Keychain, both
/// device-only: they are what makes a copied slot file useless on another phone.
struct KeychainDeviceSecrets {

    private static let service = "com.mohamed.photovault.device"

    private static func load(_ account: String) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        query.removeAll()
        return item as? Data
    }

    private static func save(_ data: Data, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        var add = query
        add.merge(attributes) { _, new in new }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
            throw KeyStoreError.unexpectedStatus(status)
        }
    }

    /// Made once, on the first migration, and never replaced: replacing the
    /// pepper would make every existing slot unreadable.
    static func pepper() -> Data? {
        if let existing = load("pepper") { return existing }
        var generator = SystemRandomNumberGenerator()
        let fresh = Data((0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) })
        try? save(fresh, account: "pepper")
        return fresh
    }

    static func deviceSecret() -> Data? {
        if let existing = load("device") { return existing }
        var generator = SystemRandomNumberGenerator()
        let fresh = Data((0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) })
        do {
            try save(fresh, account: "device")
            return fresh
        } catch {
            return nil
        }
    }

    static func biometricSecret() -> Data? {
        (try? KeychainBiometricKeyStore().loadBiometricKey())?.withUnsafeBytes { Data($0) }
    }
}
