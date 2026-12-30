import Foundation

/// Where a FreeHold server is and how to sign in to it.
public struct ServerConnection: Codable, Equatable, Sendable {
    public let server: URL
    public let authority: URL
    public let clientID: String

    public init(server: URL, authority: URL, clientID: String) {
        self.server = server
        self.authority = authority
        self.clientID = clientID
    }
}

public struct Tokens: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    /// What the provider calls the user. Only for showing who is signed in.
    public let userName: String?

    /// Tells one account from another. See `TokenGrant.identity`.
    public let identity: String?

    public init(
        accessToken: String, refreshToken: String?, expiresAt: Date, userName: String? = nil, identity: String? = nil
    ) {
        self.identity = identity
        self.userName = userName
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public struct Account: Codable, Equatable, Sendable {
    public let connection: ServerConnection
    public let tokens: Tokens

    public init(connection: ServerConnection, tokens: Tokens) {
        self.connection = connection
        self.tokens = tokens
    }
}
