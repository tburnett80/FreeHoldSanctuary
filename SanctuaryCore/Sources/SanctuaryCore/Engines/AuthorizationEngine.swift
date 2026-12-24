import Foundation

/// One attempt to sign in. The answer is only accepted when it belongs to the same attempt.
public struct AuthorizationRequest: Equatable, Sendable {
    public let page: URL
    public let redirect: String
    public let callbackScheme: String
    public let state: String
    public let verifier: String
    public let issuer: String

    public init(
        page: URL, redirect: String, callbackScheme: String, state: String, verifier: String, issuer: String
    ) {
        self.page = page
        self.redirect = redirect
        self.callbackScheme = callbackScheme
        self.state = state
        self.verifier = verifier
        self.issuer = issuer
    }
}

/// Builds and checks sign-in requests: OpenID Connect's authorization code flow with PKCE (RFC 7636).
public protocol AuthorizationEngine: Sendable {
    func request(clientID: String, at provider: IdentityProvider) throws -> AuthorizationRequest
    /// Returns the code to redeem for tokens.
    func code(from callback: URL, for request: AuthorizationRequest) throws -> String
}

public struct DefaultAuthorizationEngine: AuthorizationEngine {
    static let callbackScheme = "freehold"
    static let redirect = "freehold://signin"

    private let makeSha256: MakeSha256

    public init(makeSha256: @escaping MakeSha256) {
        self.makeSha256 = makeSha256
    }

    public func request(clientID: String, at provider: IdentityProvider) throws -> AuthorizationRequest {
        let state = Self.randomText()
        let verifier = Self.randomText()
        var hasher = makeSha256()
        hasher.update(Data(verifier.utf8))

        guard var parts = URLComponents(url: provider.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw SanctuaryError.signInProviderInvalid
        }
        let fields = [
            ("response_type", "code"),
            ("client_id", clientID),
            ("redirect_uri", Self.redirect),
            ("scope", provider.offersOfflineAccess ? "openid offline_access" : "openid"),
            ("state", state),
            ("code_challenge", Self.base64URL(hasher.digest())),
            ("code_challenge_method", "S256"),
        ]
        let query = fields.map { "\($0.0)=\(PercentEncoding.encode($0.1))" }.joined(separator: "&")
        parts.percentEncodedQuery = [parts.percentEncodedQuery, query].compactMap { $0 }.joined(separator: "&")
        guard let page = parts.url else {
            throw SanctuaryError.signInProviderInvalid
        }
        return AuthorizationRequest(
            page: page, redirect: Self.redirect, callbackScheme: Self.callbackScheme, state: state,
            verifier: verifier, issuer: provider.issuer)
    }

    public func code(from callback: URL, for request: AuthorizationRequest) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }

        guard value("state") == request.state,
            // Sent by providers that support RFC 9207.
            value("iss") == nil || value("iss") == request.issuer
        else {
            throw SanctuaryError.signInFailed
        }
        if value("error") == "access_denied" {
            throw SanctuaryError.signInCancelled
        }
        guard let code = value("code"), !code.isEmpty else {
            throw SanctuaryError.signInFailed
        }
        return code
    }

    /// 256 random bits. The system generator is cryptographically secure on every platform Swift supports.
    private static func randomText() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
