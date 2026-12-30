import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct ServerAddressEngineTests {
    private let release = DefaultServerAddressEngine(allowsLocalHTTP: false)
    private let debug = DefaultServerAddressEngine(allowsLocalHTTP: true)

    @Test(arguments: [
        ("freehold.example.com", "https://freehold.example.com"),
        ("  https://freehold.example.com/ \n", "https://freehold.example.com"),
        ("HTTPS://freehold.example.com:8443/backup//", "https://freehold.example.com:8443/backup"),
        ("192.168.1.20:5191", "https://192.168.1.20:5191"),
    ])
    func parse_ValidAddress_IsTidied(typed: String, expected: String) throws {
        #expect(try release.parse(typed).absoluteString == expected)
    }

    @Test(arguments: [
        "", "   ", "https://", "ftp://example.com", "file:///etc", "https://user:secret@example.com",
        "https://example.com?a=b", "https://example.com#x", "two words",
    ])
    func parse_NotAnAddress_Fails(typed: String) {
        #expect(throws: SanctuaryError.invalidServerAddress) { try release.parse(typed) }
    }

    @Test(arguments: [
        "http://192.168.1.20:5191", "http://10.0.0.1", "http://172.16.0.1", "http://172.31.255.1",
        "http://127.0.0.1", "http://myserver", "http://MyServer.local",
    ])
    func parse_LocalHTTP_IsOnlyAllowedInDevelopment(typed: String) throws {
        #expect(throws: SanctuaryError.httpsRequired) { try release.parse(typed) }
        #expect(throws: Never.self) { try debug.parse(typed) }
    }

    @Test(arguments: [
        "http://example.com", "http://8.8.8.8", "http://172.32.0.1", "http://172.15.0.1", "http://192.169.0.1",
        "http://192.168.1.20.example.com", "http://10.0.0.1.evil.test", "http://[2001:db8::1]",
        "http://local.example.com",
    ])
    func parse_HTTPToTheInternet_IsNeverAllowed(typed: String) {
        #expect(throws: SanctuaryError.httpsRequired) { try debug.parse(typed) }
    }
}

@Suite struct ChecksumEngineTests {
    @Test(arguments: [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (
            "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        ),
    ])
    func checksum_KnownContent_MatchesPublishedValues(content: String, expected: String) async throws {
        let folder = TemporaryFolder()
        let files = DiskLocalFileAccessor(root: folder.url)
        let file = try files.newFile()
        try Data(content.utf8).write(to: file)

        let result = try await DefaultChecksumEngine(files: files) { TestSha256() }.checksum(of: file)

        #expect(result.sha256.hex == expected)
        #expect(result.sizeBytes == content.utf8.count)
        #if canImport(CryptoKit)
        #expect(try await DefaultChecksumEngine(files: files) { CryptoKitSha256() }.checksum(of: file) == result)
        #endif
    }

    @Test func checksum_FileLargerThanOneChunk_CoversAllOfIt() async throws {
        let folder = TemporaryFolder()
        let files = DiskLocalFileAccessor(root: folder.url)
        let file = try files.newFile()
        // FIPS 180-4's third example: one million times "a". Repeated to pass the chunk size.
        try Data(repeating: UInt8(ascii: "a"), count: 1_000_000).write(to: file)
        let engine = DefaultChecksumEngine(files: files) { TestSha256() }
        #expect(
            try await engine.checksum(of: file).sha256.hex
                == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")

        let large = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0) })
        try large.write(to: file)
        #expect(
            try await engine.checksum(of: file)
                == FileChecksum(sizeBytes: 2_500_000, sha256: large.testSha256))
    }

    @Test func checksum_MissingFile_Fails() async {
        let folder = TemporaryFolder()
        let engine = DefaultChecksumEngine(files: DiskLocalFileAccessor(root: folder.url)) { TestSha256() }
        await #expect(throws: SanctuaryError.deviceStorage) {
            try await engine.checksum(of: folder.url.appendingPathComponent("none"))
        }
    }
}

@Suite struct AuthorizationEngineTests {
    private let engine = DefaultAuthorizationEngine { TestSha256() }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                .map { ($0.name, $0.value!) })
    }

    private func callback(_ query: String) -> URL { URL(string: "freehold://signin?\(query)")! }

    @Test func request_Always_UsesPKCEAndAFreshState() throws {
        let first = try engine.request(clientID: "app & co", at: Sample.provider)
        let second = try engine.request(clientID: "app & co", at: Sample.provider)

        let sent = query(first.page)
        #expect(first.page.absoluteString.hasPrefix("https://id.test/auth?"))
        #expect(sent["response_type"] == "code")
        #expect(sent["client_id"] == "app & co")
        #expect(sent["redirect_uri"] == "freehold://signin")
        #expect(sent["scope"] == "openid offline_access")
        #expect(sent["state"] == first.state)
        #expect(sent["code_challenge_method"] == "S256")
        let challenge = Data(first.verifier.utf8).testSha256.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(sent["code_challenge"] == challenge)
        #expect(!first.page.absoluteString.contains(first.verifier))
        #expect((43...128).contains(first.verifier.count))
        #expect(first.state != second.state && first.verifier != second.verifier)
    }

    @Test func request_ProviderWithOwnQueryAndNoOfflineAccess_KeepsTheQueryAndAsksForLess() throws {
        let provider = IdentityProvider(
            issuer: "x", authorizationEndpoint: URL(string: "https://id.test/auth?tenant=a%26b")!,
            tokenEndpoint: Sample.provider.tokenEndpoint, revocationEndpoint: nil, offersOfflineAccess: false)

        let sent = query(try engine.request(clientID: "app", at: provider).page)

        #expect(sent["tenant"] == "a&b")
        #expect(sent["scope"] == "openid")
    }

    @Test func code_AnswerToThisRequest_IsReturned() throws {
        let request = try engine.request(clientID: "app", at: Sample.provider)
        #expect(try engine.code(from: callback("state=\(request.state)&code=abc"), for: request) == "abc")
        let issuer = "https%3A%2F%2Fid.test%2Frealms%2Ffreehold"
        #expect(
            try engine.code(from: callback("state=\(request.state)&code=abc&iss=\(issuer)"), for: request) == "abc")
    }

    @Test(arguments: [
        "code=abc", "state=wrong&code=abc", "state=STATE", "state=STATE&code=", "state=STATE&error=server_error",
        "state=STATE&code=abc&iss=https%3A%2F%2Fevil.test", "state=wrong&error=access_denied",
    ])
    func code_AnythingElse_Fails(query: String) throws {
        let request = try engine.request(clientID: "app", at: Sample.provider)
        let answer = callback(query.replacingOccurrences(of: "STATE", with: request.state))
        #expect(throws: SanctuaryError.signInFailed) { try engine.code(from: answer, for: request) }
    }

    @Test func code_UserRefused_IsACancel() throws {
        let request = try engine.request(clientID: "app", at: Sample.provider)
        #expect(throws: SanctuaryError.signInCancelled) {
            try engine.code(from: callback("state=\(request.state)&error=access_denied"), for: request)
        }
    }
}

@Suite struct AccessTokenEngineTests {
    private let providers = FakeProviders()

    private func engine(_ accounts: FakeAccounts) -> DefaultAccessTokenEngine {
        DefaultAccessTokenEngine(
            accounts: accounts, providers: providers,
            addresses: DefaultServerAddressEngine(allowsLocalHTTP: false), now: { Sample.now })
    }

    @Test(arguments: [(String?.none, "tim"), ("new name", "new name")])
    func tokens_Name_IsKeptUntilTheProviderGivesAnother(given: String?, expected: String) {
        let old = Tokens(accessToken: "a", refreshToken: "r", expiresAt: Sample.now, userName: "tim")
        let grant = TokenGrant(accessToken: "b", refreshToken: nil, lifetimeSeconds: 60, userName: given)

        #expect(engine(FakeAccounts(nil)).tokens(from: grant, replacing: old).userName == expected)
    }

    @Test func access_ValidToken_IsUsedAsIs() async throws {
        let access = try await engine(FakeAccounts(Sample.account(expiresIn: 61))).access()
        #expect(access == Access(server: Sample.server, accessToken: "access-1"))
        #expect(providers.calls.value.isEmpty)
    }

    @Test func access_TokenAboutToExpire_IsRenewedAndSaved() async throws {
        let accounts = FakeAccounts(Sample.account(expiresIn: 60))
        #expect(try await engine(accounts).access().accessToken == "access-2")
        #expect(providers.calls.value == ["refresh refresh-1"])
        #expect(
            accounts.account.value?.tokens
                == Tokens(
                    accessToken: "access-2", refreshToken: "refresh-2",
                    expiresAt: Sample.now.addingTimeInterval(300)))
    }

    @Test func access_ProviderSendsNoNewRefreshToken_KeepsTheOldOne() async throws {
        providers.grant.value = .success(
            TokenGrant(accessToken: "access-2", refreshToken: nil, lifetimeSeconds: nil))
        let accounts = FakeAccounts(Sample.account(expiresIn: 0))
        _ = try await engine(accounts).access()
        #expect(accounts.account.value?.tokens.refreshToken == "refresh-1")
        #expect(accounts.account.value!.tokens.expiresAt > Sample.now)
    }

    @Test func access_ManyAtOnce_ShareOneRenewal() async throws {
        let accounts = FakeAccounts(Sample.account(expiresIn: 0))
        providers.duringRefresh.value = { try? await Task.sleep(for: .milliseconds(50)) }
        let engine = engine(accounts)
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<20 { group.addTask { try await engine.access().accessToken } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(tokens == Array(repeating: "access-2", count: 20))
        #expect(providers.calls.value == ["refresh refresh-1"])
    }

    @Test func access_FailedRenewal_CanBeTriedAgain() async throws {
        let accounts = FakeAccounts(Sample.account(expiresIn: 0))
        let engine = engine(accounts)
        let good = providers.grant.value
        providers.grant.value = .failure(.unreachable)
        await #expect(throws: SanctuaryError.unreachable) { try await engine.access() }
        #expect(accounts.account.value == Sample.account(expiresIn: 0))
        providers.grant.value = good
        #expect(try await engine.access().accessToken == "access-2")
    }

    @Test func access_SignedOutDuringRenewal_DoesNotSignBackIn() async {
        let accounts = FakeAccounts(Sample.account(expiresIn: 0))
        providers.duringRefresh.value = { accounts.delete() }
        await #expect(throws: SanctuaryError.signInExpired) { try await engine(accounts).access() }
        #expect(accounts.account.value == nil)
    }

    @Test func access_NoAccountOrNoWayToRenew_AsksToSignIn() async {
        await #expect(throws: SanctuaryError.signInExpired) { try await engine(FakeAccounts()).access() }
        let accounts = FakeAccounts(Sample.account(expiresIn: 0, refreshToken: nil))
        await #expect(throws: SanctuaryError.signInExpired) { try await engine(accounts).access() }
    }

    @Test func access_ProviderMovedToHTTP_NeverSendsTheToken() async {
        providers.provider.value = IdentityProvider(
            issuer: "x", authorizationEndpoint: Sample.server, tokenEndpoint: URL(string: "http://id.test/token")!,
            revocationEndpoint: nil, offersOfflineAccess: false)
        await #expect(throws: SanctuaryError.httpsRequired) {
            try await engine(FakeAccounts(Sample.account(expiresIn: 0))).access()
        }
        #expect(providers.calls.value.isEmpty)
    }
}
