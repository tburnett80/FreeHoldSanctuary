import Foundation
import SanctuaryCore
import Security

/// Keeps the account in the iPhone's Keychain. It never leaves this device, not even in a backup.
struct KeychainAccountAccessor: AccountAccessor {
    private static let installedKey = "hasBeenOpened"

    private let service: String

    init(service: String) {
        self.service = service
    }

    /// iOS keeps Keychain items after an app is deleted. Someone who installs the app again expects to start fresh.
    func forgetPreviousInstall() {
        guard !UserDefaults.standard.bool(forKey: Self.installedKey) else { return }
        if (try? delete()) != nil {
            UserDefaults.standard.set(true, forKey: Self.installedKey)
        }
    }

    func load() throws -> Account? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &found) {
        case errSecSuccess:
            // An account saved by an incompatible version is of no use. The user signs in again.
            return (found as? Data).flatMap { try? JSONDecoder().decode(Account.self, from: $0) }
        case errSecItemNotFound:
            return nil
        default:
            throw SanctuaryError.secureStorage
        }
    }

    func save(_ account: Account) throws {
        guard let data = try? JSONEncoder().encode(account) else {
            throw SanctuaryError.secureStorage
        }
        let values: [String: Any] = [
            kSecValueData as String: data,
            // Readable while the phone is locked, so an upload can continue then.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SanctuaryError.secureStorage
        }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SanctuaryError.secureStorage
        }
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "account",
        ]
    }
}
