import CryptoKit
import Foundation
import SanctuaryCore
import Security

/// Keeps private keys and encryption choices in the iPhone's Keychain. They never leave this device, not even in a
/// backup of it: the user's own copy of the key is the only one elsewhere.
struct KeychainKeyAccessor: KeyAccessor {
    private let service: String

    init(service: String) {
        self.service = service
    }

    func choice(for server: URL) throws -> EncryptionChoice? {
        try read("choice|\(server.absoluteString)").flatMap { try? JSONDecoder().decode(EncryptionChoice.self, from: $0) }
    }

    func save(_ choice: EncryptionChoice, for server: URL) throws {
        guard let data = try? JSONEncoder().encode(choice) else {
            throw SanctuaryError.secureStorage
        }
        try write(data, "choice|\(server.absoluteString)")
    }

    /// The key the list of files on the device is encrypted with, made the first time it is asked for.
    func listKey() throws -> Data {
        // Two readers at once must not each make one.
        try Self.listKeyLock.withLock {
            if let key = try read("list") {
                return key
            }
            let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try write(key, "list")
            return key
        }
    }

    private static let listKeyLock = NSLock()

    func forget(_ server: URL) throws {
        let status = SecItemDelete(item("choice|\(server.absoluteString)") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SanctuaryError.secureStorage
        }
    }

    func identity(for publicKey: String) throws -> String? {
        try read("identity|\(publicKey)").flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(identity: String, for publicKey: String) throws {
        try write(Data(identity.utf8), "identity|\(publicKey)")
    }

    func removeIdentity(for publicKey: String) throws {
        let status = SecItemDelete(item("identity|\(publicKey)") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SanctuaryError.secureStorage
        }
    }

    func userKey(for server: URL, user: String) throws -> String? {
        try text("user|\(server.absoluteString)|\(user)")
    }

    func saveUserKey(_ publicKey: String, for server: URL, user: String) throws {
        try save(publicKey, "user|\(server.absoluteString)|\(user)")
    }

    func previousKey(for server: URL) throws -> String? {
        try text("previous|\(server.absoluteString)")
    }

    func savePreviousKey(_ publicKey: String?, for server: URL) throws {
        try save(publicKey, "previous|\(server.absoluteString)")
    }

    func startedConversion(for server: URL) throws -> String? {
        try text("conversion|\(server.absoluteString)")
    }

    func saveStartedConversion(_ publicKey: String?, for server: URL) throws {
        try save(publicKey, "conversion|\(server.absoluteString)")
    }

    private func text(_ name: String) throws -> String? {
        try read(name).flatMap { String(data: $0, encoding: .utf8) }
    }

    private func save(_ text: String?, _ name: String) throws {
        if let text {
            return try write(Data(text.utf8), name)
        }
        let status = SecItemDelete(item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SanctuaryError.secureStorage
        }
    }

    private func read(_ name: String) throws -> Data? {
        var query = item(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &found) {
        case errSecSuccess: return found as? Data
        case errSecItemNotFound: return nil
        default: throw SanctuaryError.secureStorage
        }
    }

    private func write(_ data: Data, _ name: String) throws {
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(item(name) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item(name).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SanctuaryError.secureStorage
        }
    }

    private func item(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
    }
}
