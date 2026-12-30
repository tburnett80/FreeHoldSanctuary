import Foundation

public protocol UsageManager: Sendable {
    /// Nil from a server that does not say.
    func usage() async throws -> AccountUsage?
    /// How long the server keeps what the user deletes.
    func keepDeleted(days: Int) async throws
}

public struct DefaultUsageManager: UsageManager {
    private let accessTokens: any AccessTokenEngine
    private let remote: any RemoteAccountAccessor

    public init(accessTokens: any AccessTokenEngine, remote: any RemoteAccountAccessor) {
        self.accessTokens = accessTokens
        self.remote = remote
    }

    public func usage() async throws -> AccountUsage? {
        let access = try await accessTokens.access()
        return try await remote.usage(on: access.server, accessToken: access.accessToken)
    }

    public func keepDeleted(days: Int) async throws {
        let access = try await accessTokens.access()
        try await remote.setRetention(days: days, on: access.server, accessToken: access.accessToken)
    }
}
