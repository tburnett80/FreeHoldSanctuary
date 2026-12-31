import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let testServer = ProcessInfo.processInfo.environment["SANCTUARY_TEST_SERVER"]

/// The real managers, engines and HTTP accessors against a real FreeHold server and sign-in provider. Only secure
/// storage and the browser are replaced. Start the services first (see docs/TESTING.md).
@Suite(.enabled(if: testServer != nil, "SANCTUARY_TEST_SERVER is not set. Start the test services first."))
struct ServerIntegrationTests {
    private let folder = TemporaryFolder()
    private let accounts = FakeAccounts()
    private let http = HTTPClient()
    private let local: DiskLocalFileAccessor
    private let account: DefaultAccountManager
    private let library: DefaultLibraryEngine
    private let backup: DefaultBackupManager
    private let accessTokens: DefaultAccessTokenEngine

    init() {
        let makeSha256: MakeSha256 = { TestSha256() }
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: true)
        let providers = OpenIDProviderAccessor(http: http)
        accessTokens = DefaultAccessTokenEngine(
            accounts: accounts, providers: providers, addresses: addresses, now: { Date() })
        local = DiskLocalFileAccessor(root: folder.url)
        account = DefaultAccountManager(
            accounts: accounts, servers: HTTPServerConnectionAccessor(http: http), providers: providers,
            page: KeycloakPage(), addresses: addresses,
            authorization: DefaultAuthorizationEngine(makeSha256: makeSha256), accessTokens: accessTokens,
            keys: FakeKeys(), syncStates: DiskSyncStateAccessor(folder: folder.url.appending(path: "sync")), setup: FakeSetup(),
            library: TestLibrary.store(), backupSettings: MemoryBackupSettings())
        library = DefaultLibraryEngine(
            accessTokens: accessTokens, accounts: accounts, remoteFiles: HTTPRemoteFileAccessor(http: http),
            store: TestLibrary.store(), vaults: PlainVaults(files: local))
        backup = DefaultBackupManager(
            accessTokens: accessTokens, checksums: DefaultChecksumEngine(files: local, makeSha256: makeSha256),
            remoteFiles: HTTPRemoteFileAccessor(http: http), localFiles: local,
            uploader: DefaultUploadEngine(remoteFiles: HTTPRemoteFileAccessor(http: http), localFiles: local),
            rule: FakeRule(), photos: FakePhotos(),
            uploadIds: DiskUploadIdAccessor(
                file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)),
            thumbnails: DefaultThumbnailEngine(
                cache: DiskThumbnailCacheAccessor(
                    folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)),
                photos: FakePhotos(), remoteFiles: HTTPRemoteFileAccessor(http: http), makeSha256: makeSha256,
                vaults: PlainVaults(files: local), documents: FakeDocuments()),
            cache: DiskChecksumCacheAccessor(
                file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)),
            vaults: PlainVaults(files: local),
            library: library)
    }

    private func signIn() async throws { _ = try await account.signIn(to: testServer!) }

    private func picked(_ content: Data, name: String = "été 1.MOV") throws -> FileToUpload {
        let url = try local.newFile()
        try content.write(to: url)
        return FileToUpload(url: url, name: name, contentType: "video/quicktime")
    }

    private func randomData(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count / 8).flatMap { _ in withUnsafeBytes(of: generator.next()) { Array($0) } })
    }

    @Test func file_Uploaded_ComesBackIdentical() async throws {
        try await signIn()
        let content = randomData(3_000_000)
        let file = try picked(content)
        let progress = Shared<[Double]>([])

        let stored = try await backup.upload(file) { fraction in progress.change { $0.append(fraction) } }
        let listed = try #require(try await listed(library).first)
        let copy = try await backup.download(listed)

        #expect(listed == stored)
        #expect(listed.id == file.id && listed.name == "été 1.MOV" && listed.contentType == "video/quicktime")
        #expect(abs(listed.uploadedAt.timeIntervalSinceNow) < 60)
        #expect(try Data(contentsOf: copy) == content)
        #expect(copy.lastPathComponent == "été 1.MOV")
        #expect(progress.value.last == 1)
    }

    @Test(arguments: [("America/New_York", "2026-12"), ("Asia/Kolkata", "2027-01"), ("GMT", "2027-01")])
    func file_WithItsDate_IsListedInTheMonthOfThatTimeZone(zone: String, month: String) async throws {
        try await signIn()
        let remote = HTTPRemoteFileAccessor(http: http, timeZone: TimeZone(identifier: zone)!)
        // 2027-01-01 01:00 UTC
        let takenAt = Date(timeIntervalSince1970: 1_798_765_200)
        let group = UUID()
        let url = try local.newFile()
        try Data("photo".utf8).write(to: url)
        let access = try await accessTokens.access()

        let stored = try await remote.upload(
            FileToUpload(url: url, name: "IMG_1.HEIC", contentType: "image/heic", takenAt: takenAt, groupID: group), from: 0,
            checksum: FileChecksum(sizeBytes: 5, sha256: Data("photo".utf8).testSha256), to: access.server,
            accessToken: access.accessToken
        ) { _ in }

        #expect(stored.takenAt == takenAt && stored.takenMonth == month && stored.groupID == group)
    }

    @Test func delete_OwnFile_CanBeRecoveredUntilErased() async throws {
        try await signIn()
        let content = Data("gone".utf8)
        let stored = try await backup.upload(try picked(content)) { _ in }
        let remote = HTTPRemoteFileAccessor(http: http)
        let access = try await accessTokens.access()
        let (server, token) = (access.server, access.accessToken)

        try await remote.delete(id: stored.id, from: server, accessToken: token)
        // Again, which must not be an error.
        try await remote.delete(id: stored.id, from: server, accessToken: token)

        #expect(try await !listed(library).contains { $0.id == stored.id })
        await #expect(throws: SanctuaryError.fileNotFound) { try await backup.download(stored) }
        let binned = try await deleted(remote, server, token).first { $0.id == stored.id }
        #expect(binned?.eraseAt != nil)

        try await remote.restore(id: stored.id, on: server, accessToken: token)
        #expect(try await listed(library).contains { $0.id == stored.id })

        try await remote.delete(id: stored.id, from: server, accessToken: token)
        try await remote.erase(id: stored.id, from: server, accessToken: token)
        try await remote.erase(id: stored.id, from: server, accessToken: token)
        #expect(try await !deleted(remote, server, token).contains { $0.id == stored.id })
        await #expect(throws: SanctuaryError.fileNotFound) {
            try await remote.restore(id: stored.id, on: server, accessToken: token)
        }
        try await remote.emptyDeleted(on: server, accessToken: token)
        #expect(try await deleted(remote, server, token).isEmpty)
    }

    private func deleted(_ remote: HTTPRemoteFileAccessor, _ server: URL, _ token: String) async throws
        -> [RemoteFile]
    {
        var files: [RemoteFile] = []
        var after: UUID?
        repeat {
            let page = try await remote.listDeleted(after: after, on: server, accessToken: token)
            files += page.files
            after = page.next
        } while after != nil
        return files
    }

    @Test func upload_RepeatedWithTheSameFile_IsStoredOnce() async throws {
        try await signIn()
        let content = randomData(1000)
        let file = try picked(content)
        let first = try await backup.upload(file) { _ in }
        // As if the first answer had been lost.
        try FileManager.default.createDirectory(
            at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file.url)
        #expect(try await backup.upload(file) { _ in } == first)
        #expect(try await listed(library).filter { $0.id == file.id }.count == 1)
    }

    @Test func upload_LargerThanTheServerAccepts_SaysSo() async throws {
        try await signIn()
        let file = try picked(Data(count: 4_000_001))
        await #expect(throws: SanctuaryError.fileTooLarge(limitBytes: 4_000_000)) {
            try await backup.upload(file) { _ in }
        }
    }

    @Test func download_NotOnTheServer_LeavesNothingBehind() async throws {
        try await signIn()
        await #expect(throws: SanctuaryError.fileNotFound) { try await backup.download(Sample.remoteFile()) }
        #expect(folder.fileCount == 0)
    }

    @Test func files_TokenExpired_IsRenewedWithoutAsking() async throws {
        try await signIn()
        let old = try #require(accounts.account.value)
        #expect(old.tokens.refreshToken != nil)
        accounts.save(
            Account(
                connection: old.connection,
                tokens: Tokens(accessToken: "stale", refreshToken: old.tokens.refreshToken, expiresAt: .distantPast)))
        _ = try await listed(library)
        #expect(accounts.account.value!.tokens.accessToken != "stale")
        #expect(accounts.account.value!.tokens.expiresAt > Date())
    }

    @Test func files_TokenNotAccepted_AsksToSignIn() async throws {
        try await signIn()
        let old = try #require(accounts.account.value)
        accounts.save(
            Account(
                connection: old.connection,
                tokens: Tokens(accessToken: "nonsense", refreshToken: nil, expiresAt: .distantFuture)))
        await #expect(throws: SanctuaryError.signInExpired) { try await listed(library) }
    }

    @Test func signOut_Always_EndsTheProvidersSignInToo() async throws {
        try await signIn()
        let old = try #require(accounts.account.value)
        try await account.signOut()
        #expect(accounts.account.value == nil)

        let providers = OpenIDProviderAccessor(http: http)
        let provider = try await providers.provider(at: old.connection.authority)
        await #expect(throws: SanctuaryError.signInExpired) {
            try await providers.refresh(token: old.tokens.refreshToken!, clientID: "freehold-app", at: provider)
        }
    }
}

/// Plays the browser and the user: opens Keycloak's real sign-in page and fills it in with the made-up test user.
struct KeycloakPage: SignInPageAccessor {
    var user = "test-user"

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func signIn(at page: URL, callbackScheme: String) async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        let (body, _) = try await session.data(for: URLRequest(url: page))
        let html = String(decoding: body, as: UTF8.self)
        let match = try #require(html.firstMatch(of: /action="([^"]+)"/), "No sign-in form: \(html.prefix(300))")
        let action = match.1.replacingOccurrences(of: "&amp;", with: "&")

        var request = URLRequest(url: try #require(URL(string: action)))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("username=\(user)&password=local-test-only".utf8)
        let (answer, response) = try await session.data(for: request)
        let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location")
        let callback = try #require(
            location.flatMap(URL.init(string:)), "Not sent back: \(String(decoding: answer, as: UTF8.self).prefix(300))")
        #expect(callback.scheme == callbackScheme)
        return callback
    }
}
