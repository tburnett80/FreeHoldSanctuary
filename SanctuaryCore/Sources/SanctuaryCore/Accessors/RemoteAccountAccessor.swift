import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the server says the account uses and allows.
public struct AccountUsage: Codable, Equatable, Sendable {
    public let usedBytes: Int64
    /// Nil when there is no limit.
    public let limitBytes: Int64?
    /// How long deleted items are kept.
    public let deletedRetentionDays: Int

    public init(usedBytes: Int64, limitBytes: Int64?, deletedRetentionDays: Int) {
        self.usedBytes = usedBytes
        self.limitBytes = limitBytes
        self.deletedRetentionDays = deletedRetentionDays
    }
}

public protocol RemoteAccountAccessor: Sendable {
    /// Nil from a server that does not say.
    func usage(on server: URL, accessToken: String) async throws -> AccountUsage?
    func setRetention(days: Int, on server: URL, accessToken: String) async throws
}

public struct HTTPRemoteAccountAccessor: RemoteAccountAccessor {
    private struct SettingsBody: Encodable {
        let deletedRetentionDays: Int
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func usage(on server: URL, accessToken: String) async throws -> AccountUsage? {
        let (data, status) = try await http.data(for: Self.request(server, "api/v1/account", accessToken))
        switch status {
        case 200:
            guard let usage = try? JSONDecoder().decode(AccountUsage.self, from: data) else {
                throw SanctuaryError.notAFreeHoldServer
            }
            return usage
        case 404: return nil
        case 401, 403: throw SanctuaryError.signInExpired
        default: throw SanctuaryError.serverFailed(status: status)
        }
    }

    public func setRetention(days: Int, on server: URL, accessToken: String) async throws {
        var request = Self.request(server, "api/v1/account/settings", accessToken)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(SettingsBody(deletedRetentionDays: days))
        let (_, status) = try await http.data(for: request)
        switch status {
        case 204: return
        case 401, 403: throw SanctuaryError.signInExpired
        default: throw SanctuaryError.serverFailed(status: status)
        }
    }

    private static func request(_ server: URL, _ path: String, _ accessToken: String) -> URLRequest {
        var request = URLRequest(url: server.appending(path: path))
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }
}
