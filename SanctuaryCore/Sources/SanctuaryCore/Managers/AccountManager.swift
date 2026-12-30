import Foundation

public protocol AccountManager: Sendable {
    /// The server the user is signed in to, if any.
    func currentServer() throws -> URL?
    /// The name of who is signed in, when the provider has said.
    func currentUser() throws -> String?
    /// Finds the server, lets the user sign in and remembers the account.
    func signIn(to serverAddress: String) async throws -> URL
    /// Always forgets the account on this device, even when the provider cannot be told.
    func signOut() async throws
}

public struct DefaultAccountManager: AccountManager {
    private let accounts: any AccountAccessor
    private let servers: any ServerConnectionAccessor
    private let providers: any IdentityProviderAccessor
    private let page: any SignInPageAccessor
    private let addresses: any ServerAddressEngine
    private let authorization: any AuthorizationEngine
    private let accessTokens: any AccessTokenEngine

    public init(
        accounts: any AccountAccessor, servers: any ServerConnectionAccessor,
        providers: any IdentityProviderAccessor, page: any SignInPageAccessor, addresses: any ServerAddressEngine,
        authorization: any AuthorizationEngine, accessTokens: any AccessTokenEngine
    ) {
        self.accounts = accounts
        self.servers = servers
        self.providers = providers
        self.page = page
        self.addresses = addresses
        self.authorization = authorization
        self.accessTokens = accessTokens
    }

    public func currentServer() throws -> URL? {
        try accounts.load()?.connection.server
    }

    public func currentUser() throws -> String? {
        try accounts.load()?.tokens.userName
    }

    public func signIn(to serverAddress: String) async throws -> URL {
        let connection = try await servers.connection(to: addresses.parse(serverAddress))
        try addresses.check(connection.authority)
        let provider = try await providers.provider(at: connection.authority)
        try addresses.check(provider.authorizationEndpoint)
        try addresses.check(provider.tokenEndpoint)

        let request = try authorization.request(clientID: connection.clientID, at: provider)
        let callback = try await page.signIn(at: request.page, callbackScheme: request.callbackScheme)
        let code = try authorization.code(from: callback, for: request)
        let grant: TokenGrant
        do {
            grant = try await providers.redeem(
                code: code, verifier: request.verifier, redirect: request.redirect, clientID: connection.clientID,
                at: provider)
        } catch SanctuaryError.signInExpired {
            // A new code that is refused is a failed sign-in, not an old one that ran out.
            throw SanctuaryError.signInFailed
        }

        try accounts.save(Account(connection: connection, tokens: accessTokens.tokens(from: grant, replacing: nil)))
        return connection.server
    }

    public func signOut() async throws {
        // Forget the account even when it cannot be read.
        let account = try? accounts.load()
        try accounts.delete()

        guard let account, let token = account.tokens.refreshToken else { return }
        // Best effort: the provider may be out of reach, and the user is signed out here either way.
        if let provider = try? await providers.provider(at: account.connection.authority),
            let endpoint = provider.revocationEndpoint, (try? addresses.check(endpoint)) != nil
        {
            try? await providers.revoke(token: token, clientID: account.connection.clientID, at: provider)
        }
    }
}
