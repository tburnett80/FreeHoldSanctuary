import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct OpenIDProviderAccessor: IdentityProviderAccessor {
    private struct Discovery: Decodable {
        let issuer: String
        let authorization_endpoint: URL
        let token_endpoint: URL
        let revocation_endpoint: URL?
        let scopes_supported: [String]?
    }

    private struct TokenBody: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double?
        let id_token: String?
    }

    private struct ErrorBody: Decodable {
        let error: String
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func provider(at authority: URL) async throws -> IdentityProvider {
        let page = authority.appending(path: ".well-known/openid-configuration")
        var request = URLRequest(url: page)
        // Asked for before a token is renewed, so an unreachable provider must not hold the app long.
        request.timeoutInterval = 15
        let (data, status) = try await http.data(for: request)
        guard status == 200,
            let found = try? JSONDecoder().decode(Discovery.self, from: data),
            // Required by the standard, so one provider cannot pose as another.
            Self.withoutTrailingSlash(found.issuer) == Self.withoutTrailingSlash(authority.absoluteString)
        else {
            throw SanctuaryError.signInProviderInvalid
        }
        return IdentityProvider(
            issuer: found.issuer,
            authorizationEndpoint: found.authorization_endpoint,
            tokenEndpoint: found.token_endpoint,
            revocationEndpoint: found.revocation_endpoint,
            offersOfflineAccess: found.scopes_supported?.contains("offline_access") ?? false)
    }

    public func redeem(
        code: String, verifier: String, redirect: String, clientID: String, at provider: IdentityProvider
    ) async throws -> TokenGrant {
        try await requestTokens(
            [
                ("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier),
                ("redirect_uri", redirect), ("client_id", clientID),
            ],
            at: provider)
    }

    public func refresh(token: String, clientID: String, at provider: IdentityProvider) async throws -> TokenGrant {
        try await requestTokens(
            [("grant_type", "refresh_token"), ("refresh_token", token), ("client_id", clientID)], at: provider)
    }

    public func revoke(token: String, clientID: String, at provider: IdentityProvider) async throws {
        guard let endpoint = provider.revocationEndpoint else { return }
        let (_, status) = try await http.data(for: Self.form(
            [("token", token), ("token_type_hint", "refresh_token"), ("client_id", clientID)], to: endpoint))
        guard status == 200 else {
            throw SanctuaryError.serverFailed(status: status)
        }
    }

    private func requestTokens(_ fields: [(String, String)], at provider: IdentityProvider) async throws
        -> TokenGrant
    {
        let (data, status) = try await http.data(for: Self.form(fields, to: provider.tokenEndpoint))
        guard status == 200 else {
            if (400..<500).contains(status),
                (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error == "invalid_grant"
            {
                throw SanctuaryError.signInExpired
            }
            throw status >= 500 ? SanctuaryError.serverFailed(status: status) : SanctuaryError.signInFailed
        }
        guard let body = try? JSONDecoder().decode(TokenBody.self, from: data) else {
            throw SanctuaryError.signInProviderInvalid
        }
        return TokenGrant(
            accessToken: body.access_token, refreshToken: body.refresh_token, lifetimeSeconds: body.expires_in,
            userName: body.id_token.flatMap(Self.claims)?.userName,
            identity: body.id_token.flatMap(Self.claims)?.identity)
    }

    private struct Claims: Decodable {
        let iss: String?
        let sub: String?
        let preferred_username: String?
        let email: String?
        let name: String?

        var userName: String? { preferred_username ?? email ?? name }

        var identity: String? {
            guard let iss, let sub else { return nil }
            return "\(iss) \(sub)"
        }
    }

    /// What an ID token says. The signature is not checked: the token came straight from the provider, and what it
    /// says only tells this device's accounts apart and names them. It is never trusted for access.
    private static func claims(in idToken: String) -> Claims? {
        let parts = idToken.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        return try? JSONDecoder().decode(Claims.self, from: data)
    }

    private static func form(_ fields: [(String, String)], to endpoint: URL) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 15
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(
            fields.map { "\($0.0)=\(PercentEncoding.encode($0.1))" }.joined(separator: "&").utf8)
        return request
    }

    private static func withoutTrailingSlash(_ address: String) -> String {
        address.hasSuffix("/") ? String(address.dropLast()) : address
    }
}
