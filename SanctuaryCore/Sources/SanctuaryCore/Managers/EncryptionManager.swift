import Foundation

/// Where the account stands with encryption.
public enum EncryptionStatus: Equatable, Sendable {
    case off
    case on(publicKey: String)
    /// A new account: the user decides, once.
    case undecided
    /// The account is encrypted, and this device does not have its private key yet.
    case needsKey
}

/// A key that was just made and is not in use yet.
public struct NewKey: Equatable, Sendable {
    public let identity: String
    public let publicKey: String
}

public protocol EncryptionManager: Sendable {
    /// Works out where the account stands. Nothing is sent before this has settled on `on` or `off`.
    func status() async throws -> EncryptionStatus
    /// What was settled before, without asking the server. Good enough to show the app, not to send anything.
    func remembered() -> EncryptionStatus?
    func turnOff() async throws
    func newKey() throws -> NewKey
    /// Takes the user's backup of the private key of an account that is already encrypted.
    func importKey(_ identity: String) async throws -> EncryptionStatus
    /// The private key this user's account was last encrypted with, when it is still on this device.
    func keptKey() throws -> String?
    /// The private key of the account, when it is here.
    func privateKey() throws -> String?
    /// The backup of a private key, locked to the password when one is given.
    func backup(of identity: String, password: String) async throws -> String
    /// The private key in a backup that was pasted or opened.
    func key(inBackup backup: Data, password: String) async throws -> String
    /// Takes the account's private key off this device. The account stays encrypted.
    func removeKey() throws
}

public struct DefaultEncryptionManager: EncryptionManager {
    private let accessTokens: any AccessTokenEngine
    private let accountKeys: any AccountKeyAccessor
    private let remoteFiles: any RemoteFileAccessor
    private let accounts: any AccountAccessor
    private let keys: any KeyAccessor
    private let crypto: any CryptoPrimitives
    private let backups: any KeyBackupEngine

    public init(
        accessTokens: any AccessTokenEngine, accountKeys: any AccountKeyAccessor,
        remoteFiles: any RemoteFileAccessor, accounts: any AccountAccessor, keys: any KeyAccessor,
        crypto: any CryptoPrimitives, backups: any KeyBackupEngine
    ) {
        self.accessTokens = accessTokens
        self.accountKeys = accountKeys
        self.remoteFiles = remoteFiles
        self.accounts = accounts
        self.keys = keys
        self.crypto = crypto
        self.backups = backups
    }

    public func status() async throws -> EncryptionStatus {
        let server = try server()
        let choice = try keys.choice(for: server)
        let access = try await accessTokens.access()
        let answer = try await accountKeys.publicKey(on: access.server, accessToken: access.accessToken)

        switch answer {
        case .key(let publicKey):
            guard try identity(for: publicKey) != nil else {
                // Nothing may go out in the clear while the key is missing.
                if choice == .off {
                    try keys.forget(server)
                }
                return .needsKey
            }
            try keys.save(.on(publicKey: publicKey), for: server)
            try rememberUser(of: publicKey, on: server)
            return .on(publicKey: publicKey)
        case .none, .unsupported:
            // An account with nothing in it, as after the server was set up anew, can take the same key again.
            if answer == .none, case .on(let publicKey) = choice, try identity(for: publicKey) != nil,
                try await remoteFiles.list(after: nil, on: access.server, accessToken: access.accessToken)
                    .files.isEmpty
            {
                try await accountKeys.setPublicKey(publicKey, on: access.server, accessToken: access.accessToken)
                return .on(publicKey: publicKey)
            }
            // A server that has forgotten the key, or claims to, must not get files in the clear.
            if case .on = choice {
                throw SanctuaryError.encryptionKeyMissingOnServer
            }
            if choice == nil, answer == .none {
                let page = try await remoteFiles.list(after: nil, on: access.server, accessToken: access.accessToken)
                if page.files.isEmpty {
                    return .undecided
                }
            }
            try keys.save(.off, for: server)
            return .off
        }
    }

    public func remembered() -> EncryptionStatus? {
        guard let server = try? server(), let choice = try? keys.choice(for: server) else { return nil }
        return try? settled(choice)
    }

    public func turnOff() async throws {
        try keys.save(.off, for: try server())
    }

    public func newKey() throws -> NewKey {
        let identity = AgeIdentity.random()
        return NewKey(identity: identity.text, publicKey: try identity.recipient(crypto).text)
    }

    public func importKey(_ text: String) async throws -> EncryptionStatus {
        let (identity, publicKey) = try read(text)
        let server = try server()
        let access = try await accessTokens.access()
        // The server's key is only believed when the user's private key gives the same one.
        guard try await accountKeys.publicKey(on: access.server, accessToken: access.accessToken) == .key(publicKey)
        else { throw SanctuaryError.wrongKey }
        try keys.save(identity: identity.text, for: publicKey)
        try keys.save(.on(publicKey: publicKey), for: server)
        try rememberUser(of: publicKey, on: server)
        return .on(publicKey: publicKey)
    }

    public func keptKey() throws -> String? {
        let server = try server()
        guard let user = try accounts.load()?.tokens.identity,
            let publicKey = try keys.userKey(for: server, user: user)
        else { return nil }
        return try identity(for: publicKey)?.text
    }

    public func privateKey() throws -> String? {
        guard case .on(let publicKey) = try keys.choice(for: try server()) else { return nil }
        return try identity(for: publicKey)?.text
    }

    public func backup(of identity: String, password: String) async throws -> String {
        let (identity, publicKey) = try read(identity)
        return try backups.backup(identity: identity.text, publicKey: publicKey, password: password)
    }

    public func key(inBackup backup: Data, password: String) async throws -> String {
        try backups.identity(in: backup, password: password)
    }

    public func removeKey() throws {
        guard case .on(let publicKey) = try keys.choice(for: try server()) else { return }
        try keys.removeIdentity(for: publicKey)
    }

    private func read(_ text: String) throws -> (AgeIdentity, String) {
        guard let identity = AgeIdentity(text) else { throw SanctuaryError.invalidKey }
        return (identity, try identity.recipient(crypto).text)
    }

    /// The private key kept for a public key, only if it really belongs to it.
    private func identity(for publicKey: String) throws -> AgeIdentity? {
        guard let identity = try keys.identity(for: publicKey).flatMap({ AgeIdentity($0) }),
            try identity.recipient(crypto).text == publicKey
        else { return nil }
        return identity
    }

    private func settled(_ choice: EncryptionChoice) throws -> EncryptionStatus {
        switch choice {
        case .off: .off
        case .on(let publicKey): try identity(for: publicKey) != nil ? .on(publicKey: publicKey) : .needsKey
        }
    }

    /// Noted while the server says the account is this key's, so that it is only ever offered to the same user.
    private func rememberUser(of publicKey: String, on server: URL) throws {
        guard let user = try accounts.load()?.tokens.identity else { return }
        try keys.saveUserKey(publicKey, for: server, user: user)
    }

    private func server() throws -> URL {
        guard let server = try accounts.load()?.connection.server else { throw SanctuaryError.signInExpired }
        return server
    }
}
