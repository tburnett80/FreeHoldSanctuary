import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct AccountManagerTests {
    private let accounts = FakeAccounts()
    private let providers = FakeProviders()

    private func manager(servers: FakeServers = FakeServers(), page: FakePage = FakePage())
        -> DefaultAccountManager
    {
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: false)
        return DefaultAccountManager(
            accounts: accounts, servers: servers, providers: providers, page: page, addresses: addresses,
            authorization: DefaultAuthorizationEngine { TestSha256() },
            accessTokens: DefaultAccessTokenEngine(
                accounts: accounts, providers: providers, addresses: addresses, now: { Sample.now }))
    }

    @Test func signIn_Succeeds_RemembersTheAccount() async throws {
        #expect(try manager().currentServer() == nil)
        #expect(try await manager().signIn(to: "freehold.test") == Sample.server)
        #expect(providers.calls.value == ["redeem the-code freehold://signin app"])
        #expect(
            accounts.account.value
                == Account(
                    connection: Sample.connection,
                    tokens: Tokens(
                        accessToken: "access-2", refreshToken: "refresh-2",
                        expiresAt: Sample.now.addingTimeInterval(300))))
        #expect(try manager().currentServer() == Sample.server)
    }

    @Test func signIn_Cancelled_ChangesNothing() async {
        let page = FakePage { _ in throw SanctuaryError.signInCancelled }
        await #expect(throws: SanctuaryError.signInCancelled) { try await manager(page: page).signIn(to: "a.test") }
        #expect(accounts.account.value == nil)
        #expect(providers.calls.value.isEmpty)
    }

    @Test func signIn_AnswerFromAnotherAttempt_IsNotRedeemed() async {
        let page = FakePage { _ in URL(string: "freehold://signin?code=x&state=forged")! }
        await #expect(throws: SanctuaryError.signInFailed) { try await manager(page: page).signIn(to: "a.test") }
        #expect(providers.calls.value.isEmpty)
    }

    @Test func signIn_CodeRefused_IsAFailedSignIn() async {
        providers.grant.value = .failure(.signInExpired)
        await #expect(throws: SanctuaryError.signInFailed) { try await manager().signIn(to: "a.test") }
        #expect(accounts.account.value == nil)
    }

    @Test func signIn_ProviderWithoutHTTPS_NeverShowsThePage() async {
        let page = FakePage { _ in
            Issue.record("The sign-in page was shown.")
            throw SanctuaryError.signInFailed
        }
        let servers = FakeServers(authority: URL(string: "http://id.test")!)
        await #expect(throws: SanctuaryError.httpsRequired) {
            try await manager(servers: servers, page: page).signIn(to: "a.test")
        }

        for unsafe in 0..<2 {
            let http = URL(string: "http://id.test/x")!, https = URL(string: "https://id.test/x")!
            providers.provider.value = IdentityProvider(
                issuer: "x", authorizationEndpoint: unsafe == 0 ? http : https,
                tokenEndpoint: unsafe == 1 ? http : https, revocationEndpoint: nil, offersOfflineAccess: false)
            await #expect(throws: SanctuaryError.httpsRequired) {
                try await manager(page: page).signIn(to: "a.test")
            }
        }
    }

    @Test func signOut_SignedIn_ForgetsTheAccountAndTellsTheProvider() async throws {
        accounts.save(Sample.account())
        try await manager().signOut()
        #expect(accounts.account.value == nil)
        #expect(providers.calls.value == ["revoke refresh-1"])
    }

    @Test func signOut_ProviderOutOfReachOrAccountUnreadable_StillForgetsTheAccount() async throws {
        accounts.save(Sample.account())
        providers.revokeError.value = .unreachable
        try await manager().signOut()
        #expect(accounts.account.value == nil)

        accounts.save(Sample.account())
        accounts.loadError.value = .secureStorage
        try await manager().signOut()
        #expect(accounts.account.value == nil)
    }
}

@Suite struct BackupManagerTests {
    private let folder = TemporaryFolder()
    private let remote = FakeRemoteFiles()
    private let local: DiskLocalFileAccessor
    private let manager: DefaultBackupManager

    init() {
        local = DiskLocalFileAccessor(root: folder.url)
        manager = DefaultBackupManager(
            accessTokens: FakeAccess(), checksums: DefaultChecksumEngine(files: local) { TestSha256() },
            remoteFiles: remote, localFiles: local)
    }

    private func picked(_ content: String = "hello") throws -> FileToUpload {
        let url = try local.newFile()
        try Data(content.utf8).write(to: url)
        return FileToUpload(url: url, name: "a.txt", contentType: "text/plain")
    }

    @Test func files_SeveralPages_AreAllReturnedNewestFirst() async throws {
        let files = (0..<3).map { Sample.remoteFile(name: "\($0)") }
        remote.pages.value = [
            RemoteFilePage(files: Array(files[0...1]), next: files[1].id), RemoteFilePage(files: [files[2]], next: nil),
        ]
        #expect(try await manager.files().map(\.name) == ["2", "1", "0"])
        #expect(remote.asked.value == [nil, files[1].id])
    }

    @Test func files_EmptyPageThatPointsOnwards_Stops() async throws {
        remote.pages.value = [RemoteFilePage(files: [], next: UUID())]
        #expect(try await manager.files().isEmpty)
    }

    @Test func upload_Stored_RemovesTheLocalCopy() async throws {
        let file = try picked()
        let stored = try await manager.upload(file) { _ in }
        #expect(stored.id == file.id)
        #expect(stored.sha256 == Data("hello".utf8).testSha256)
        #expect(folder.fileCount == 0)
    }

    @Test func upload_Fails_KeepsTheLocalCopyForAnotherTry() async throws {
        let file = try picked()
        let working = remote.uploadAnswer.value
        remote.uploadAnswer.value = { _, _ in throw SanctuaryError.unreachable }
        await #expect(throws: SanctuaryError.unreachable) { try await manager.upload(file) { _ in } }
        #expect(folder.fileCount == 1)

        remote.uploadAnswer.value = working
        #expect(try await manager.upload(file) { _ in }.id == file.id)
    }

    @Test(arguments: 0..<3)
    func upload_ServerRecordedSomethingElse_KeepsTheLocalCopy(difference: Int) async throws {
        remote.uploadAnswer.value = { file, checksum in
            RemoteFile(
                id: difference == 0 ? UUID() : file.id, name: file.name, contentType: file.contentType,
                sizeBytes: difference == 1 ? 1 : checksum.sizeBytes,
                sha256: difference == 2 ? Data([1]) : checksum.sha256, uploadedAt: Sample.now)
        }
        let file = try picked()
        await #expect(throws: SanctuaryError.uploadDamaged) { try await manager.upload(file) { _ in } }
        #expect(folder.fileCount == 1)
    }

    @Test func download_Identical_IsReturnedUnderItsOwnName() async throws {
        let content = Data("holiday".utf8)
        remote.content.value = .success(content)
        let copy = try await manager.download(Sample.remoteFile(content, name: "IMG 1.HEIC"))
        #expect(copy.lastPathComponent == "IMG 1.HEIC")
        #expect(try Data(contentsOf: copy) == content)

        manager.discard(copy)
        #expect(folder.fileCount == 0)
    }

    @Test(arguments: ["holidaz", "holida", ""])
    func download_NotIdentical_IsNotKept(received: String) async throws {
        remote.content.value = .success(Data(received.utf8))
        await #expect(throws: SanctuaryError.downloadDamaged) {
            try await manager.download(Sample.remoteFile(Data("holiday".utf8)))
        }
        #expect(folder.fileCount == 0)
    }

    @Test func download_Fails_LeavesNothingBehind() async {
        remote.content.value = .failure(.fileNotFound)
        await #expect(throws: SanctuaryError.fileNotFound) { try await manager.download(Sample.remoteFile()) }
        #expect(folder.fileCount == 0)
    }
}
