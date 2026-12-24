import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct DiskLocalFileAccessorTests {
    private let folder = TemporaryFolder()

    @Test(arguments: [
        ("IMG_0001.HEIC", "IMG_0001.HEIC"), ("été 🌞.jpg", "été 🌞.jpg"), ("", "file"), ("..", "_."),
        (".hidden", "_hidden"), ("../../etc/passwd", "_._.._etc_passwd"), ("a\\b:c\u{0}d\n.txt", "a_b_c_d_.txt"),
    ])
    func rename_AnyName_StaysInItsOwnFolder(name: String, expected: String) throws {
        let files = DiskLocalFileAccessor(root: folder.url)
        let file = try files.newFile()
        try Data("x".utf8).write(to: file)
        let renamed = try files.rename(file, to: name)
        #expect(renamed.lastPathComponent == expected)
        #expect(renamed.deletingLastPathComponent() == file.deletingLastPathComponent())
        #expect(try Data(contentsOf: renamed) == Data("x".utf8))
    }

    @Test func safeName_TooLong_KeepsTheExtension() {
        let long = DiskLocalFileAccessor.safeName(String(repeating: "é", count: 500) + ".mov")
        #expect(long.utf8.count <= 200 && long.hasSuffix("é.mov"))
        #expect(DiskLocalFileAccessor.safeName(String(repeating: "a", count: 500)).utf8.count == 200)
        #expect(DiskLocalFileAccessor.safeName("a." + String(repeating: "b", count: 500)).utf8.count == 200)
    }

    @Test func remove_FileElsewhere_IsLeftAlone() throws {
        let files = DiskLocalFileAccessor(root: folder.url.appendingPathComponent("app"))
        let other = folder.url.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let precious = other.appendingPathComponent("precious")
        try Data("x".utf8).write(to: precious)
        files.remove(precious)
        files.removeAll()
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }
}

/// Answers requests without a network.
final class StubProtocol: URLProtocol {
    typealias Answer = @Sendable (URLRequest) -> (Int, String)?
    static let answers = Shared<[String: Answer]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let (status, body) = Self.answers.value[request.url!.host()!]?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A client whose requests to the returned server get this answer. Nil means that the connection is lost.
    static func client(_ answer: @escaping Answer) -> (HTTPClient, URL) {
        let host = "h\(UUID().uuidString.lowercased()).test"
        answers.change { $0[host] = answer }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return (HTTPClient(configuration: configuration), URL(string: "https://\(host)/base")!)
    }
}

@Suite struct HTTPServerConnectionAccessorTests {
    @Test func connection_FreeHoldServer_ReturnsWhereToSignIn() async throws {
        let path = Shared<String?>(nil)
        let (http, server) = StubProtocol.client { request in
            path.value = request.url?.path()
            return (200, #"{"authority":"https://id.test/realms/a","clientId":"app"}"#)
        }
        let connection = try await HTTPServerConnectionAccessor(http: http).connection(to: server)
        #expect(connection.authority.absoluteString == "https://id.test/realms/a")
        #expect(connection.clientID == "app")
        #expect(connection.server == server)
        #expect(path.value == "/base/api/v1/connection")
    }

    @Test(arguments: [
        (404, ""), (200, "<html>Welcome</html>"), (200, #"{"authority":"","clientId":"app"}"#),
        (200, #"{"authority":"https://id.test","clientId":""}"#),
        (500, #"{"authority":"https://id.test","clientId":"app"}"#),
    ])
    func connection_AnythingElse_IsNotAFreeHoldServer(status: Int, body: String) async {
        let (http, server) = StubProtocol.client { _ in (status, body) }
        await #expect(throws: SanctuaryError.notAFreeHoldServer) {
            try await HTTPServerConnectionAccessor(http: http).connection(to: server)
        }
    }

    @Test func connection_NoAnswer_IsUnreachable() async {
        let (http, server) = StubProtocol.client { _ in nil }
        await #expect(throws: SanctuaryError.unreachable) {
            try await HTTPServerConnectionAccessor(http: http).connection(to: server)
        }
    }
}

@Suite struct OpenIDProviderAccessorTests {
    private func discovery(_ issuer: String) -> String {
        """
        {"issuer":"\(issuer)","authorization_endpoint":"https://id.test/a","token_endpoint":"https://id.test/t",
         "scopes_supported":["openid","offline_access"]}
        """
    }

    @Test func provider_SameIssuer_IsAccepted() async throws {
        let (http, authority) = StubProtocol.client { request in
            (200, #"{"issuer":"https://\#(request.url!.host()!)/base/","authorization_endpoint":"https://id.test/a","token_endpoint":"https://id.test/t","scopes_supported":["offline_access"]}"#)
        }
        let provider = try await OpenIDProviderAccessor(http: http).provider(at: authority)
        #expect(provider.offersOfflineAccess)
        #expect(provider.revocationEndpoint == nil)
    }

    @Test func provider_AnotherIssuerOrNoDiscovery_IsRejected() async {
        let other = discovery("https://evil.test")
        for answer in [(200, other), (404, ""), (200, "{}")] {
            let (http, authority) = StubProtocol.client { _ in answer }
            await #expect(throws: SanctuaryError.signInProviderInvalid) {
                try await OpenIDProviderAccessor(http: http).provider(at: authority)
            }
        }
    }

    private func provider(_ endpoint: URL) -> IdentityProvider {
        IdentityProvider(
            issuer: "x", authorizationEndpoint: endpoint, tokenEndpoint: endpoint, revocationEndpoint: endpoint,
            offersOfflineAccess: true)
    }

    @Test(arguments: [
        (400, #"{"error":"invalid_grant"}"#, SanctuaryError.signInExpired),
        (400, #"{"error":"invalid_client"}"#, .signInFailed), (401, "", .signInFailed),
        (503, "", .serverFailed(status: 503)), (200, "{}", .signInProviderInvalid),
    ])
    func refresh_Refused_SaysWhy(status: Int, body: String, expected: SanctuaryError) async {
        let (http, endpoint) = StubProtocol.client { _ in (status, body) }
        await #expect(throws: expected) {
            try await OpenIDProviderAccessor(http: http).refresh(
                token: "a", clientID: "app", at: provider(endpoint))
        }
    }

    @Test func revoke_Refused_Fails() async throws {
        let (http, endpoint) = StubProtocol.client { _ in (400, "") }
        let accessor = OpenIDProviderAccessor(http: http)
        await #expect(throws: SanctuaryError.serverFailed(status: 400)) {
            try await accessor.revoke(token: "a", clientID: "app", at: provider(endpoint))
        }
        let without = IdentityProvider(
            issuer: "x", authorizationEndpoint: endpoint, tokenEndpoint: endpoint, revocationEndpoint: nil,
            offersOfflineAccess: true)
        try await accessor.revoke(token: "a", clientID: "app", at: without)
    }
}

@Suite struct HTTPRemoteFileAccessorTests {
    private static let id = UUID(uuidString: "0B9B7C4E-3F0B-4B52-9D7B-0C6F1D2E3A4B")!
    private static let stored = """
        {"id":"\(id.uuidString.lowercased())","name":"a.txt","contentType":"text/plain","sizeBytes":5,
         "sha256":"AQI=","uploadedAt":"2026-12-24T02:51:05.1234567+00:00"}
        """

    private func upload(_ answer: @escaping StubProtocol.Answer, name: String = "a.txt") async throws -> RemoteFile {
        let folder = TemporaryFolder()
        let file = try DiskLocalFileAccessor(root: folder.url).newFile()
        try Data("hello".utf8).write(to: file)
        let (http, server) = StubProtocol.client(answer)
        return try await HTTPRemoteFileAccessor(http: http).upload(
            FileToUpload(id: Self.id, url: file, name: name, contentType: "text/plain"),
            checksum: FileChecksum(sizeBytes: 5, sha256: Data([1, 2])), to: server, accessToken: "secret"
        ) { _ in }
    }

    @Test(arguments: [200, 201])
    func upload_Accepted_ReturnsTheServersRecord(status: Int) async throws {
        let sent = Shared<URLRequest?>(nil)
        let file = try await upload(
            { request in
                sent.value = request
                return (status, Self.stored)
            }, name: "été; a\"b.txt")
        #expect(file.id == Self.id && file.sizeBytes == 5 && file.sha256 == Data([1, 2]))
        #expect(file.uploadedAt == Date(timeIntervalSince1970: 1_798_080_665))

        let request = try #require(sent.value)
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path() == "/base/api/v1/files/\(Self.id.uuidString)")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "Content-Digest") == "sha-256=:AQI=:")
        #expect(
            request.value(forHTTPHeaderField: "Content-Disposition")
                == "attachment; filename*=UTF-8''%C3%A9t%C3%A9%3B%20a%22b.txt")
    }

    @Test(arguments: [
        (413, #"{"code":"file_too_large","limitBytes":7}"#, SanctuaryError.fileTooLarge(limitBytes: 7)),
        (413, "<html>nginx</html>", .fileTooLarge(limitBytes: nil)),
        (507, #"{"code":"user_limit_reached","limitBytes":9}"#, .userLimitReached(limitBytes: 9)),
        (507, #"{"code":"server_storage_full"}"#, .serverStorageFull),
        (400, #"{"code":"content_mismatch"}"#, .uploadDamaged), (409, #"{"code":"id_in_use"}"#, .uploadDamaged),
        (401, "", .signInExpired), (403, "", .signInExpired), (503, "", .serverFailed(status: 503)),
        (200, "not json", .notAFreeHoldServer),
        (
            200,
            #"{"id":"0B9B7C4E-3F0B-4B52-9D7B-0C6F1D2E3A4B","name":"a","contentType":"a","sizeBytes":1,"sha256":"","uploadedAt":"x"}"#,
            .notAFreeHoldServer
        ),
    ])
    func upload_Refused_SaysWhy(status: Int, body: String, expected: SanctuaryError) async {
        await #expect(throws: expected) { try await upload { _ in (status, body) } }
    }

    @Test func list_WithAfter_AsksForThatPage() async throws {
        let query = Shared<String?>(nil)
        let (http, server) = StubProtocol.client { request in
            query.value = request.url?.query()
            return (200, #"{"files":[\#(Self.stored)],"next":null}"#)
        }
        let page = try await HTTPRemoteFileAccessor(http: http).list(
            after: Self.id, on: server, accessToken: "secret")
        #expect(page.files.map(\.id) == [Self.id] && page.next == nil)
        #expect(query.value == "after=\(Self.id.uuidString)")
    }
}
