import Foundation

/// What was settled about encryption for the account on a server.
public enum EncryptionChoice: Codable, Equatable, Sendable {
    case off
    /// Files are encrypted for this public key, "age1...".
    case on(publicKey: String)
}

/// What this device keeps about encryption. Private keys never leave the device through it.
public protocol KeyAccessor: Sendable {
    func choice(for server: URL) throws -> EncryptionChoice?
    func save(_ choice: EncryptionChoice, for server: URL) throws
    /// Forgets the choice, as on signing out. Private keys stay.
    func forget(_ server: URL) throws
    /// The private key, "AGE-SECRET-KEY-1...", that belongs to a public key.
    func identity(for publicKey: String) throws -> String?
    func save(identity: String, for publicKey: String) throws
    func removeIdentity(for publicKey: String) throws
    /// The public key a user of a server last had their account encrypted for. Kept when they sign out.
    func userKey(for server: URL, user: String) throws -> String?
    func saveUserKey(_ publicKey: String, for server: URL, user: String) throws
    /// The public key being replaced on a server, while part of the account is still locked to it.
    func previousKey(for server: URL) throws -> String?
    func savePreviousKey(_ publicKey: String?, for server: URL) throws
    /// The public key this device asked the server to encrypt the account with, until that is finished.
    func startedConversion(for server: URL) throws -> String?
    func saveStartedConversion(_ publicKey: String?, for server: URL) throws
}
