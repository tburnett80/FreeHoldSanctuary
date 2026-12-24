import Foundation

public protocol ServerConnectionAccessor: Sendable {
    /// Asks a FreeHold server how to sign in to it.
    func connection(to server: URL) async throws -> ServerConnection
}
