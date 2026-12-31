import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)

private let testServer = ProcessInfo.processInfo.environment["SANCTUARY_TEST_SERVER"]

/// Encryption with a real server, on a Mac or the iOS Simulator, as `test-user`, which must have no files the first time. Its key is
/// fixed, because an account's key can never be replaced, so the next run imports it instead of setting it.
@Suite(.enabled(if: testServer != nil, "SANCTUARY_TEST_SERVER is not set."), .serialized)
struct EncryptionIntegrationTests {
    private static let identity = AgeIdentity(secret: Data((0..<32).map { UInt8($0 &* 7 &+ 1) }))

    private let folder = TemporaryFolder()
    private let state = TemporaryFolder()
    private let accounts = FakeAccounts()
    private let keys = FakeKeys()
    private let http = HTTPClient()
    private let crypto = CryptoKitPrimitives()

    private var files: DiskLocalFileAccessor { DiskLocalFileAccessor(root: folder.url) }
    private var accessTokens: DefaultAccessTokenEngine {
        DefaultAccessTokenEngine(
            accounts: accounts, providers: OpenIDProviderAccessor(http: http),
            addresses: DefaultServerAddressEngine(allowsLocalHTTP: true), now: { Date() })
    }
    private var encryption: DefaultEncryptionManager {
        DefaultEncryptionManager(
            accessTokens: accessTokens, accountKeys: HTTPAccountKeyAccessor(http: http),
            remoteFiles: HTTPRemoteFileAccessor(http: http), accounts: accounts, keys: keys, crypto: crypto,
            backups: DefaultKeyBackupEngine(crypto: crypto))
    }
    private var keyChanges: DefaultKeyChangeManager {
        let makeSha256: MakeSha256 = { CryptoKitSha256() }
        return DefaultKeyChangeManager(
            accessTokens: accessTokens, accountKeys: HTTPAccountKeyAccessor(http: http),
            changes: HTTPKeyChangeAccessor(http: http), remoteFiles: HTTPRemoteFileAccessor(http: http),
            records: HTTPRemoteRecordAccessor(http: http), keys: keys,
            rekeying: DefaultRekeyEngine(crypto: crypto, files: files, makeSha256: makeSha256),
            uploadIds: DiskUploadIdAccessor(file: state.url.appending(path: "ids")), accounts: accounts,
            crypto: crypto)
    }
    private var backup: DefaultBackupManager {
        let makeSha256: MakeSha256 = { CryptoKitSha256() }
        let remote = HTTPRemoteFileAccessor(http: http)
        let vaults = DefaultVaultEngine(
            accounts: accounts, keys: keys, crypto: crypto, files: files, makeSha256: makeSha256)
        return DefaultBackupManager(
            accessTokens: accessTokens, checksums: DefaultChecksumEngine(files: files, makeSha256: makeSha256),
            remoteFiles: remote, localFiles: files,
            uploader: DefaultUploadEngine(remoteFiles: remote, localFiles: files), rule: FakeRule(),
            photos: FakePhotos(), uploadIds: DiskUploadIdAccessor(file: state.url.appending(path: "ids")),
            thumbnails: NoThumbnails(), cache: DiskChecksumCacheAccessor(file: state.url.appending(path: "sums")),
            vaults: vaults,
            library: DefaultLibraryEngine(
                accessTokens: accessTokens, accounts: accounts, remoteFiles: remote,
                store: TestLibrary.store(state.url.appending(path: "library")), vaults: vaults))
    }

    private func signIn(_ user: String) async throws {
        let account = DefaultAccountManager(
            accounts: accounts, servers: HTTPServerConnectionAccessor(http: http),
            providers: OpenIDProviderAccessor(http: http), page: KeycloakPage(user: user),
            addresses: DefaultServerAddressEngine(allowsLocalHTTP: true),
            authorization: DefaultAuthorizationEngine(makeSha256: { CryptoKitSha256() }),
            accessTokens: accessTokens, keys: keys,
            syncStates: DiskSyncStateAccessor(folder: state.url), setup: FakeSetup(),
            library: TestLibrary.store(), backupSettings: MemoryBackupSettings())
        _ = try await account.signIn(to: testServer!)
    }

    @Test func encryptedFile_UploadedAndDownloaded_IsIdenticalAndRecognised() async throws {
        try await signIn("test-user")
        var status = try await encryption.status()
        if status == .undecided {
            try await keyChanges.encrypt(with: Self.identity.text)
            _ = try await keyChanges.advance()
            status = try await encryption.status()
        } else if status == .needsKey {
            status = try await encryption.importKey(Self.identity.text)
        }
        #expect(status == .on(publicKey: try Self.identity.recipient(crypto).text))

        let content = Data((0..<3_000_000).map { _ in UInt8.random(in: .min ... .max) })
        func picked() throws -> FileToUpload {
            let url = try files.newFile()
            try content.write(to: url)
            return FileToUpload(url: url, name: "encrypted.mov", contentType: "video/quicktime")
        }
        let stored = try await backup.upload(try picked()) { _ in }
        #expect(stored.contentTag != nil && stored.sizeBytes > Int64(content.count))

        let found = try #require(try await backup.existing(try picked()))
        #expect(found.id == stored.id)
        #expect(try Data(contentsOf: try await backup.download(found)) == content)
    }
}

/// Run once before the test users are approved: it is also what makes the server know them.
@Suite(.enabled(if: testServer != nil && ProcessInfo.processInfo.environment["SANCTUARY_TEST_UNAPPROVED"] != nil))
struct ApprovalIntegrationTests {
    @Test(arguments: ["test-user", "test-user-2"])
    func status_NotYetApproved_SaysSo(user: String) async throws {
        let http = HTTPClient()
        let accounts = FakeAccounts()
        let keys = FakeKeys()
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: true)
        let providers = OpenIDProviderAccessor(http: http)
        let accessTokens = DefaultAccessTokenEngine(
            accounts: accounts, providers: providers, addresses: addresses, now: { Date() })
        let account = DefaultAccountManager(
            accounts: accounts, servers: HTTPServerConnectionAccessor(http: http), providers: providers,
            page: KeycloakPage(user: user), addresses: addresses,
            authorization: DefaultAuthorizationEngine(makeSha256: { CryptoKitSha256() }),
            accessTokens: accessTokens, keys: keys,
            syncStates: DiskSyncStateAccessor(
                folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)), setup: FakeSetup(),
            library: TestLibrary.store(), backupSettings: MemoryBackupSettings())
        _ = try await account.signIn(to: testServer!)
        let encryption = DefaultEncryptionManager(
            accessTokens: accessTokens, accountKeys: HTTPAccountKeyAccessor(http: http),
            remoteFiles: HTTPRemoteFileAccessor(http: http), accounts: accounts, keys: keys,
            crypto: CryptoKitPrimitives(),
            backups: DefaultKeyBackupEngine(crypto: CryptoKitPrimitives()))
        await #expect(throws: SanctuaryError.accountPending) { _ = try await encryption.status() }
    }
}
#endif
