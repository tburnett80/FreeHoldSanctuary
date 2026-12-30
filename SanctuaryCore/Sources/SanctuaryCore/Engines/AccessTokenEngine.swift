import Foundation

public struct Access: Equatable, Sendable {
    public let server: URL
    public let accessToken: String

    public init(server: URL, accessToken: String) {
        self.server = server
        self.accessToken = accessToken
    }
}

public protocol AccessTokenEngine: Sendable {
    /// Returns a token that is still valid, renewing it first when needed.
    func access() async throws -> Access
    func tokens(from grant: TokenGrant, replacing old: Tokens?) -> Tokens
}

/// An actor, because a provider may accept each refresh token only once. Requests made at the same time share one
/// renewal instead of each using the same refresh token.
public actor DefaultAccessTokenEngine: AccessTokenEngine {
    /// Renew early, so a token does not expire on its way to the server.
    private static let marginSeconds: TimeInterval = 60
    /// Used when the provider does not say how long a token lasts.
    private static let assumedLifetimeSeconds: Double = 300

    private let accounts: any AccountAccessor
    private let providers: any IdentityProviderAccessor
    private let addresses: any ServerAddressEngine
    private let now: @Sendable () -> Date
    private var renewal: (oldToken: String, task: Task<Access, any Error>)?

    public init(
        accounts: any AccountAccessor, providers: any IdentityProviderAccessor, addresses: any ServerAddressEngine,
        now: @escaping @Sendable () -> Date
    ) {
        self.accounts = accounts
        self.providers = providers
        self.addresses = addresses
        self.now = now
    }

    public func access() async throws -> Access {
        guard let account = try accounts.load() else {
            throw SanctuaryError.signInExpired
        }
        if account.tokens.expiresAt > now().addingTimeInterval(Self.marginSeconds) {
            return Access(server: account.connection.server, accessToken: account.tokens.accessToken)
        }
        guard let refreshToken = account.tokens.refreshToken else {
            throw SanctuaryError.signInExpired
        }

        if let renewal, renewal.oldToken == refreshToken {
            return try await renewal.task.value
        }
        // Not tied to the caller: cancelling one upload must not lose a refresh token that was already used.
        let task = Task { try await self.renew(account, with: refreshToken) }
        renewal = (refreshToken, task)
        defer {
            if renewal?.oldToken == refreshToken {
                renewal = nil
            }
        }
        return try await task.value
    }

    public nonisolated func tokens(from grant: TokenGrant, replacing old: Tokens?) -> Tokens {
        Tokens(
            accessToken: grant.accessToken,
            refreshToken: grant.refreshToken ?? old?.refreshToken,
            expiresAt: now().addingTimeInterval(grant.lifetimeSeconds ?? Self.assumedLifetimeSeconds),
            userName: grant.userName ?? old?.userName,
            identity: grant.identity ?? old?.identity)
    }

    private func renew(_ account: Account, with refreshToken: String) async throws -> Access {
        let connection = account.connection
        let provider = try await providers.provider(at: connection.authority)
        try addresses.check(provider.tokenEndpoint)
        let grant = try await providers.refresh(token: refreshToken, clientID: connection.clientID, at: provider)

        // The user may have signed out, or in as someone else, while this was running.
        guard try accounts.load() == account else {
            throw SanctuaryError.signInExpired
        }
        try accounts.save(Account(connection: connection, tokens: tokens(from: grant, replacing: account.tokens)))
        return Access(server: connection.server, accessToken: grant.accessToken)
    }
}
