import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the server says about the account's public key.
public enum ServerKey: Equatable, Sendable {
    /// The server is from before encryption.
    case unsupported
    case none
    case key(String)
}

public protocol AccountKeyAccessor: Sendable {
    func publicKey(on server: URL, accessToken: String) async throws -> ServerKey
    /// Stores the account's public key. It can never be replaced.
    func setPublicKey(_ publicKey: String, on server: URL, accessToken: String) async throws
}

public struct HTTPAccountKeyAccessor: AccountKeyAccessor {
    private struct KeyBody: Codable {
        let publicKey: String
    }

    private struct ProblemBody: Decodable {
        let code: String?
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func publicKey(on server: URL, accessToken: String) async throws -> ServerKey {
        var request = Self.request(server, accessToken)
        // Asked for before anything else is done, so an unreachable server must not hold the app long.
        request.timeoutInterval = 15
        let (data, status) = try await http.data(for: request)
        switch status {
        case 200:
            guard let body = try? JSONDecoder().decode(KeyBody.self, from: data) else {
                throw SanctuaryError.notAFreeHoldServer
            }
            return .key(body.publicKey)
        case 404: return Self.code(data) == "no_key" ? .none : .unsupported
        case 405: return .unsupported
        default: throw Self.error(status, data)
        }
    }

    public func setPublicKey(_ publicKey: String, on server: URL, accessToken: String) async throws {
        var request = Self.request(server, accessToken)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(KeyBody(publicKey: publicKey))
        let (data, status) = try await http.data(for: request)
        // 202 says the server now encrypts what the account already has.
        guard status == 204 || status == 202 else {
            throw Self.error(status, data)
        }
    }

    private static func request(_ server: URL, _ accessToken: String) -> URLRequest {
        var request = URLRequest(url: server.appending(path: "api/v1/account/key"))
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func code(_ data: Data) -> String? {
        (try? JSONDecoder().decode(ProblemBody.self, from: data))?.code
    }

    private static func error(_ status: Int, _ data: Data) -> SanctuaryError {
        switch (status, code(data)) {
        case (_, "approval_pending"): .accountPending
        case (_, "access_declined"): .accountDeclined
        case (_, "access_removed"): .accountRemoved
        case (401, _), (403, _): .signInExpired
        case (_, "content_tags_missing"): .contentTagsMissing
        case (_, "key_exists"), (_, "account_has_files"): .encryptionNotPossible
        default: .serverFailed(status: status)
        }
    }
}
