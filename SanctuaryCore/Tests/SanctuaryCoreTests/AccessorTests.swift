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
    static let headers = Shared<[String: [String: String]]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let (status, body) = Self.answers.value[request.url!.host()!]?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: Self.headers.value[request.url!.host()!])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A client whose requests to the returned server get this answer. Nil means that the connection is lost.
    static func client(headers: [String: String] = [:], _ answer: @escaping Answer) -> (HTTPClient, URL) {
        let host = "h\(UUID().uuidString.lowercased()).test"
        Self.headers.change { $0[host] = headers }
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

    private static func idToken(_ claims: String) -> String {
        let payload = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "head.\(payload).signature"
    }

    @Test(arguments: [
        (idToken(#"{"preferred_username":"tim","email":"t@example.test"}"#), String?.some("tim")),
        (idToken(#"{"email":"t@example.test","name":"T"}"#), "t@example.test"),
        (idToken(#"{"name":"T"}"#), "T"), (idToken(#"{"sub":"1"}"#), nil), (idToken(#"{"iss":"https://id.test","sub":"1"}"#), nil), ("nonsense", nil), ("a.%%.c", nil),
    ])
    func refresh_IDToken_SaysWhoIsSignedIn(token: String, name: String?) async throws {
        let (http, endpoint) = StubProtocol.client { _ in (200, #"{"access_token":"a","id_token":"\#(token)"}"#) }
        let grant = try await OpenIDProviderAccessor(http: http).refresh(
            token: "r", clientID: "app", at: provider(endpoint))
        #expect(grant.userName == name)
            #expect(grant.identity == (token.contains(Self.idToken(#"{"iss":"https://id.test","sub":"1"}"#)) ? "https://id.test 1" : nil))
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

    private func upload(_ answer: @escaping StubProtocol.Answer, name: String = "a.txt", offset: Int64 = 0)
        async throws -> RemoteFile
    {
        let folder = TemporaryFolder()
        let file = try DiskLocalFileAccessor(root: folder.url).newFile()
        try Data("hello".utf8).write(to: file)
        let (http, server) = StubProtocol.client(answer)
        return try await HTTPRemoteFileAccessor(http: http).upload(
            FileToUpload(id: Self.id, url: file, name: name, contentType: "text/plain"), from: offset,
            checksum: FileChecksum(sizeBytes: 5, sha256: Data([1, 2])), to: server, accessToken: "secret"
        ) { _ in }
    }

    @Test(arguments: [(Int64(0), String?.none), (3, "3")])
    func upload_Offset_IsSentOnlyWhenContinuing(offset: Int64, header: String?) async throws {
        let sent = Shared<URLRequest?>(nil)
        _ = try await upload(
            { request in
                sent.value = request
                return (201, Self.stored)
            }, offset: offset)
        #expect(sent.value?.value(forHTTPHeaderField: "Upload-Offset") == header)
    }

    @Test(arguments: [
        (#"{"code":"upload_in_progress"}"#, SanctuaryError.uploadInProgress),
        (#"{"code":"offset_mismatch","offsetBytes":4}"#, .uploadOffsetMismatch(offset: 4)),
    ])
    func upload_CannotContinueYet_SaysWhy(body: String, expected: SanctuaryError) async {
        await #expect(throws: expected) { _ = try await upload { _ in (409, body) } }
    }

    @Test func upload_ChosenFolder_IsSentEncoded() async throws {
        let sent = Shared<URLRequest?>(nil)
        let folder = TemporaryFolder()
        let file = try DiskLocalFileAccessor(root: folder.url).newFile()
        try Data("hello".utf8).write(to: file)
        let (http, server) = StubProtocol.client { request in
            sent.value = request
            return (201, Self.stored)
        }
        _ = try await HTTPRemoteFileAccessor(http: http).upload(
            FileToUpload(id: Self.id, url: file, name: "a", contentType: "x", folder: "Fam/Zoë"), from: 0,
            checksum: FileChecksum(sizeBytes: 5, sha256: Data([1])), to: server, accessToken: "secret"
        ) { _ in }
        #expect(sent.value?.value(forHTTPHeaderField: "FreeHold-Folder") == "Fam%2FZo%C3%AB")
    }

    @Test(arguments: [
        (#"{"code":"invalid_folder"}"#, 400, SanctuaryError.invalidFolder),
        (#"{"code":"folder_unavailable"}"#, 409, .folderUnavailable),
    ])
    func upload_FolderRefused_SaysWhy(body: String, status: Int, expected: SanctuaryError) async {
        await #expect(throws: expected) { _ = try await upload { _ in (status, body) } }
    }

    @Test func list_ThumbnailAndFolder_AreRead() async throws {
        let body = Self.stored.dropLast() + #","hasThumbnail":true,"folder":"Family"}"#
        let (http, server) = StubProtocol.client { _ in (200, #"{"files":[\#(body)],"next":null}"#) }
        let file = try await HTTPRemoteFileAccessor(http: http).list(after: nil, on: server, accessToken: "s").files[0]
        #expect(file.hasThumbnail == true && file.folder == "Family")
    }

    @Test(arguments: [(200, #"{"folders":["a"]}"#, [String]?.some(["a"])), (404, "", nil)])
    func folders_AreReadFromAServerThatHasThem(status: Int, body: String, expected: [String]?) async throws {
        let (http, server) = StubProtocol.client { request in
            request.url!.path().hasSuffix("/api/v1/files/folders") ? (status, body) : (500, "")
        }
        let folders = try await HTTPRemoteFileAccessor(http: http).folders(on: server, accessToken: "s")
        #expect(folders == expected)
    }

    @Test func folders_ServerFails_Throws() async {
        let (http, server) = StubProtocol.client { _ in (500, "") }
        await #expect(throws: SanctuaryError.serverFailed(status: 500)) {
            _ = try await HTTPRemoteFileAccessor(http: http).folders(on: server, accessToken: "s")
        }
    }

    @Test(arguments: [(204, true), (413, false)])
    func uploadThumbnail_SendsItsDigest(status: Int, stored: Bool) async {
        let sent = Shared<URLRequest?>(nil)
        let (http, server) = StubProtocol.client { request in
            sent.value = request
            return (status, "")
        }
        let accepted = (try? await HTTPRemoteFileAccessor(http: http).uploadThumbnail(
            SealedRecord(content: Data("p".utf8)), sha256: Data([1, 2]), of: Self.id, on: server, accessToken: "s", unmeteredOnly: true))
            != nil
        #expect(accepted == stored)
        #expect(sent.value?.httpMethod == "PUT" && sent.value?.url?.path().hasSuffix("/thumbnail") == true)
        #expect(sent.value?.value(forHTTPHeaderField: "Content-Digest") == "sha-256=:AQI=:")
    }

    @Test(arguments: [(200, Data?.some(Data("p".utf8))), (404, nil)])
    func thumbnail_IsReadWhenThere(status: Int, expected: Data?) async throws {
        let (http, server) = StubProtocol.client { _ in (status, status == 200 ? "p" : "") }
        let picture = try await HTTPRemoteFileAccessor(http: http).thumbnail(
            of: Self.id, on: server, accessToken: "s", unmeteredOnly: false)
        #expect(picture?.content == expected)
    }

    @Test(arguments: [204, 404])
    func deleteThumbnail_GoneOrNot_IsDone(status: Int) async throws {
        let sent = Shared<URLRequest?>(nil)
        let (http, server) = StubProtocol.client { request in
            sent.value = request
            return (status, "")
        }
        try await HTTPRemoteFileAccessor(http: http).deleteThumbnail(of: Self.id, on: server, accessToken: "s")
        #expect(sent.value?.httpMethod == "DELETE" && sent.value?.url?.path().hasSuffix("/thumbnail") == true)
    }

    @Test func thumbnail_ServerFails_Throws() async {
        let (http, server) = StubProtocol.client { _ in (500, "") }
        await #expect(throws: SanctuaryError.serverFailed(status: 500)) {
            _ = try await HTTPRemoteFileAccessor(http: http).thumbnail(
                of: Self.id, on: server, accessToken: "s", unmeteredOnly: false)
        }
    }

    private func offset(_ status: Int, _ headers: [String: String] = [:]) async throws -> Int64 {
        let (http, server) = StubProtocol.client(headers: headers) { request in
            request.httpMethod == "HEAD" && request.url!.path().hasSuffix("/\(Self.id.uuidString)/upload")
                ? (status, "") : (500, "")
        }
        return try await HTTPRemoteFileAccessor(http: http).uploadOffset(
            of: Self.id, on: server, accessToken: "secret")
    }

    @Test func uploadOffset_Held_IsRead() async throws {
        #expect(try await offset(204, ["Upload-Offset": "12"]) == 12)
        #expect(try await offset(204) == 0)
    }

    @Test(arguments: [404, 405])
    func uploadOffset_ServerCannotContinue_IsNothing(status: Int) async throws {
        #expect(try await offset(status) == 0)
    }

    @Test(arguments: [(401, SanctuaryError.signInExpired), (503, .serverFailed(status: 503))])
    func uploadOffset_Refused_SaysWhy(status: Int, expected: SanctuaryError) async {
        await #expect(throws: expected) { _ = try await offset(status) }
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

    #if canImport(Darwin)
    @Test(arguments: [(true, false), (false, true)])
    func download_WiFiOnly_RefusesMobileData(unmeteredOnly: Bool, allowsExpensive: Bool) async throws {
        let allowed = Shared<Bool?>(nil)
        let (http, server) = StubProtocol.client { request in
            allowed.value = request.allowsExpensiveNetworkAccess
            return (200, "content")
        }
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let copy = folder.url.appending(path: "copy")
        try await HTTPRemoteFileAccessor(http: http).download(
            id: Self.id, from: server, accessToken: "secret", to: copy, unmeteredOnly: unmeteredOnly)
        #expect(allowed.value == allowsExpensive)
        #expect(try Data(contentsOf: copy) == Data("content".utf8))
    }
    #endif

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

    @Test func storedFolders_Listed_AreReadAndNoneFromAnOlderServer() async throws {
        let (http, server) = StubProtocol.client { _ in
            (200, #"{"folders":[{"id":"\#(Self.id)","path":"Family","key":null,"info":null}]}"#)
        }
        let folders = try await HTTPRemoteFileAccessor(http: http).storedFolders(on: server, accessToken: "t")
        #expect(folders == [StoredFolder(id: Self.id, path: "Family")])
        let (old, oldServer) = StubProtocol.client { _ in (404, "") }
        #expect(try await HTTPRemoteFileAccessor(http: old).storedFolders(on: oldServer, accessToken: "t").isEmpty)
    }

    @Test(arguments: [204, 404])
    func deleteFolder_GoneOrNeverThere_Succeeds(status: Int) async throws {
        let seen = Shared<String?>(nil)
        let (http, server) = StubProtocol.client { request in
            seen.value = "\(request.httpMethod!) \(request.url!.path())"
            return (status, "")
        }
        try await HTTPRemoteFileAccessor(http: http).deleteFolder(id: Self.id, on: server, accessToken: "t")
        #expect(seen.value == "DELETE /base/api/v1/folders/\(Self.id.uuidString.lowercased())")
    }
}
