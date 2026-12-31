import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The server's part in encrypting an account that has data, and in moving it to another key.
public protocol KeyChangeAccessor: Sendable {
    /// Nil from a server that does not say.
    func progress(on server: URL, accessToken: String) async throws -> KeyChangeProgress?
    /// The tags of files stored unencrypted, which the server needs before it encrypts them.
    func setContentTags(_ tags: [FileContentTag], publicKey: String, on server: URL, accessToken: String) async throws
    func unsigned(after: String?, on server: URL, accessToken: String) async throws -> UnsignedPage
    func sendCodes(_ codes: CodeSet, on server: URL, accessToken: String) async throws
    func replaceKey(with publicKey: String, on server: URL, accessToken: String) async throws
    func cancelReplacement(on server: URL, accessToken: String) async throws
    func replacementItems(after: String?, on server: URL, accessToken: String) async throws -> ReplacementPage
    func sendReplacement(_ items: ReplacementSet, on server: URL, accessToken: String) async throws
    func otherKeyItems(on server: URL, accessToken: String) async throws -> OtherKeyItems
}

public struct HTTPKeyChangeAccessor: KeyChangeAccessor {
    private struct AccountBody: Decodable {
        let encryption: KeyChangeProgress?
    }

    private struct TagsBody: Encodable {
        let publicKey: String
        let tags: [FileContentTag]
    }

    private struct KeyBody: Encodable {
        let publicKey: String
        /// This app moves stored folders' names too. The server refuses the change from one that does not say so.
        let folders = true
    }

    private struct ProblemBody: Decodable {
        let code: String?
        let missing: Int?
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func progress(on server: URL, accessToken: String) async throws -> KeyChangeProgress? {
        let body: AccountBody = try await get("api/v1/account", on: server, accessToken)
        return body.encryption
    }

    public func setContentTags(
        _ tags: [FileContentTag], publicKey: String, on server: URL, accessToken: String
    ) async throws {
        try await send("PUT", "api/v1/files/content-tags", TagsBody(publicKey: publicKey, tags: tags), server, accessToken)
    }

    public func unsigned(after: String?, on server: URL, accessToken: String) async throws -> UnsignedPage {
        try await get("api/v1/account/encryption/unsigned", after: after, on: server, accessToken)
    }

    public func sendCodes(_ codes: CodeSet, on server: URL, accessToken: String) async throws {
        try await send("PUT", "api/v1/account/encryption/codes", codes, server, accessToken)
    }

    public func replaceKey(with publicKey: String, on server: URL, accessToken: String) async throws {
        try await send("POST", "api/v1/account/key/replacement", KeyBody(publicKey: publicKey), server, accessToken)
    }

    public func cancelReplacement(on server: URL, accessToken: String) async throws {
        try await send("DELETE", "api/v1/account/key/replacement", String?.none, server, accessToken)
    }

    public func replacementItems(after: String?, on server: URL, accessToken: String) async throws -> ReplacementPage {
        try await get("api/v1/account/key/replacement/items", after: after, on: server, accessToken)
    }

    public func sendReplacement(_ items: ReplacementSet, on server: URL, accessToken: String) async throws {
        try await send("PUT", "api/v1/account/key/replacement/items", items, server, accessToken)
    }

    public func otherKeyItems(on server: URL, accessToken: String) async throws -> OtherKeyItems {
        try await get("api/v1/account/key/others", on: server, accessToken)
    }

    private func get<Body: Decodable>(
        _ path: String, after: String? = nil, on server: URL, _ accessToken: String
    ) async throws -> Body {
        var address = server.appending(path: path)
        if let after {
            address.append(queryItems: [URLQueryItem(name: "after", value: after)])
        }
        let (data, status) = try await http.data(for: Self.request(address, accessToken))
        guard status == 200 else { throw Self.error(status, data) }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else {
            throw SanctuaryError.notAFreeHoldServer
        }
        return body
    }

    private func send(
        _ method: String, _ path: String, _ body: (some Encodable)?, _ server: URL, _ accessToken: String
    ) async throws {
        var request = Self.request(server.appending(path: path), accessToken)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, status) = try await http.data(for: request)
        guard (200..<300).contains(status) else { throw Self.error(status, data) }
    }

    private static func request(_ address: URL, _ accessToken: String) -> URLRequest {
        var request = URLRequest(url: address)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func error(_ status: Int, _ data: Data) -> SanctuaryError {
        switch (status, (try? JSONDecoder().decode(ProblemBody.self, from: data))?.code) {
        case (_, "approval_pending"): .accountPending
        case (_, "access_declined"): .accountDeclined
        case (_, "access_removed"): .accountRemoved
        case (401, _), (403, _): .signInExpired
        case (_, "content_tags_missing"): .contentTagsMissing
        case (_, "key_exists"): .encryptionNotPossible
        case (_, "replacement_in_progress"): .keyChangeUnderWay
        case (_, "not_signing"), (_, "not_replacing"), (_, "encryption_not_on"): .keyChangeMovedOn
        default: .serverFailed(status: status)
        }
    }
}
