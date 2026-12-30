import Foundation

public struct IdentityProvider: Equatable, Sendable {
    public let issuer: String
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    /// Whether the provider can keep a user signed in for longer than its web session.
    public let offersOfflineAccess: Bool

    public init(
        issuer: String, authorizationEndpoint: URL, tokenEndpoint: URL, revocationEndpoint: URL?,
        offersOfflineAccess: Bool
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.offersOfflineAccess = offersOfflineAccess
    }
}

public struct TokenGrant: Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let lifetimeSeconds: Double?
    /// What the provider calls the user. Only for showing who is signed in.
    public let userName: String?

    /// Who the provider says this is, the same for one account and no other: its issuer and subject.
    public let identity: String?

    public init(
        accessToken: String, refreshToken: String?, lifetimeSeconds: Double?, userName: String? = nil,
        identity: String? = nil
    ) {
        self.identity = identity
        self.userName = userName
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.lifetimeSeconds = lifetimeSeconds
    }
}

/// Talks to an OpenID Connect provider. Standard protocol only, so any compliant provider works.
public protocol IdentityProviderAccessor: Sendable {
    func provider(at authority: URL) async throws -> IdentityProvider
    func redeem(code: String, verifier: String, redirect: String, clientID: String, at provider: IdentityProvider)
        async throws -> TokenGrant
    /// Throws `signInExpired` when the provider no longer accepts the refresh token.
    func refresh(token: String, clientID: String, at provider: IdentityProvider) async throws -> TokenGrant
    func revoke(token: String, clientID: String, at provider: IdentityProvider) async throws
}
