import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPServerConnectionAccessor: ServerConnectionAccessor {
    private struct Body: Decodable {
        let authority: String
        let clientId: String
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func connection(to server: URL) async throws -> ServerConnection {
        let (data, status) = try await http.data(for: URLRequest(url: server.appending(path: "api/v1/connection")))
        guard status == 200,
            let body = try? JSONDecoder().decode(Body.self, from: data),
            let authority = URL(string: body.authority), authority.host() != nil, !body.clientId.isEmpty
        else {
            throw SanctuaryError.notAFreeHoldServer
        }
        return ServerConnection(server: server, authority: authority, clientID: body.clientId)
    }
}
