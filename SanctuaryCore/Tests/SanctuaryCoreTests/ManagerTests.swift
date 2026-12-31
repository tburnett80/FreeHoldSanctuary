import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct AccountManagerTests {
    private let accounts = FakeAccounts()
    private let providers = FakeProviders()
    private let keys = FakeKeys()
    private let setup = FakeSetup()
    private let store = TestLibrary.store()
    private let backupSettings = MemoryBackupSettings()

    private func manager(servers: FakeServers = FakeServers(), page: FakePage = FakePage())
        -> DefaultAccountManager
    {
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: false)
        return DefaultAccountManager(
            accounts: accounts, servers: servers, providers: providers, page: page, addresses: addresses,
            authorization: DefaultAuthorizationEngine { TestSha256() },
            accessTokens: DefaultAccessTokenEngine(
                accounts: accounts, providers: providers, addresses: addresses, now: { Sample.now }),
            keys: keys,
            syncStates: DiskSyncStateAccessor(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)),
            setup: setup, library: store, backupSettings: backupSettings)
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
        #expect(try manager().currentUser() == nil)
    }

    @Test func signIn_New_StartsSetupAndFinishingEndsIt() async throws {
        #expect(!manager().isSettingUp())
        _ = try await manager().signIn(to: "freehold.test")
        #expect(manager().isSettingUp())
        manager().finishSetup()
        #expect(!manager().isSettingUp())
    }

    @Test func signOut_DuringSetup_EndsIt() async throws {
        _ = try await manager().signIn(to: "freehold.test")
        try await manager().signOut()
        #expect(!manager().isSettingUp())
    }

    @Test func signOut_Always_ForgetsTheCountsAndKeepsTheChoices() async throws {
        _ = try await manager().signIn(to: "freehold.test")
        var settings = BackupSettings(isOn: true, wifiOnly: false)
        settings.lastBackup = Sample.now
        settings.lastTotals = BackupTotals(backedUp: 3, waiting: 1, failed: 0, at: Sample.now)
        backupSettings.save(settings)

        try await manager().signOut()

        #expect(backupSettings.load() == BackupSettings(isOn: true, wifiOnly: false))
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

    @Test func signOut_AndSignInAsAnother_RemoveTheSavedLibrary() async throws {
        try store.save(LibraryIndex(server: Sample.server))
        accounts.save(Sample.account())
        try await manager().signOut()
        #expect(try store.index() == nil)

        try store.save(LibraryIndex(server: Sample.server))
        _ = try await manager().signIn(to: "freehold.test")
        #expect(try store.index() == nil)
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
    private let ids = TemporaryFolder()
    private let remote = FakeRemoteFiles()
    private let local: DiskLocalFileAccessor
    private let manager: DefaultBackupManager
    private let rule = FakeRule()
    private let store = TestLibrary.store()

    init() {
        local = DiskLocalFileAccessor(root: folder.url)
        manager = DefaultBackupManager(
            accessTokens: FakeAccess(), checksums: DefaultChecksumEngine(files: local) { TestSha256() },
            remoteFiles: remote, localFiles: local,
            uploader: DefaultUploadEngine(remoteFiles: remote, localFiles: local), rule: rule,
            photos: FakePhotos(),
            uploadIds: DiskUploadIdAccessor(file: ids.url.appending(path: "ids")), thumbnails: NoThumbnails(),
            cache: DiskChecksumCacheAccessor(file: ids.url.appending(path: "checksums")),
            vaults: PlainVaults(files: local),
            library: DefaultLibraryEngine(
                accessTokens: FakeAccess(), accounts: TestLibrary.account(), remoteFiles: remote, store: store,
                vaults: PlainVaults(files: local)))
    }

    private func picked(_ content: String = "hello") throws -> FileToUpload {
        let url = try local.newFile()
        try Data(content.utf8).write(to: url)
        return FileToUpload(url: url, name: "a.txt", contentType: "text/plain")
    }

    @Test func folders_Encrypting_AreTakenFromTheList() async throws {
        let engine = DefaultLibraryEngine(
            accessTokens: FakeAccess(), accounts: TestLibrary.account(), remoteFiles: remote, store: store,
            vaults: FixedVaults(files: local))
        let encrypting = DefaultBackupManager(
            accessTokens: FakeAccess(), checksums: DefaultChecksumEngine(files: local) { TestSha256() },
            remoteFiles: remote, localFiles: local,
            uploader: DefaultUploadEngine(remoteFiles: remote, localFiles: local), rule: rule, photos: FakePhotos(),
            uploadIds: DiskUploadIdAccessor(file: ids.url.appending(path: "ids")), thumbnails: NoThumbnails(),
            cache: DiskChecksumCacheAccessor(file: ids.url.appending(path: "checksums")),
            vaults: FixedVaults(files: local), library: engine)
        var filed = Sample.remoteFile(name: "a")
        // The folder above it is offered too.
        filed.folder = "Family/Scans"
        remote.held.value = [filed, Sample.remoteFile(name: "b")]

        #expect(try await encrypting.folders() == ["Family", "Family/Scans"])
    }

    @Test func folders_Encrypting_IncludeStoredOnesThatCanBeRead() async throws {
        let engine = DefaultLibraryEngine(
            accessTokens: FakeAccess(), accounts: TestLibrary.account(), remoteFiles: remote, store: store,
            vaults: FixedVaults(files: local))
        let encrypting = DefaultBackupManager(
            accessTokens: FakeAccess(), checksums: DefaultChecksumEngine(files: local) { TestSha256() },
            remoteFiles: remote, localFiles: local,
            uploader: DefaultUploadEngine(remoteFiles: remote, localFiles: local), rule: rule, photos: FakePhotos(),
            uploadIds: DiskUploadIdAccessor(file: ids.url.appending(path: "ids")), thumbnails: NoThumbnails(),
            cache: DiskChecksumCacheAccessor(file: ids.url.appending(path: "checksums")),
            vaults: FixedVaults(files: local), library: engine)
        // One that cannot be read.
        remote.storedFolderList.value = [StoredFolder(id: UUID(), key: "age1other", info: Data("x".utf8))]

        #expect(try await encrypting.folders() == [])
    }

    @Test func clash_NamesInTheFolderAnyCase_AreFoundAndNumbered() async throws {
        var filed = Sample.remoteFile(name: "Report.pdf")
        filed.folder = "Family"
        var elsewhere = Sample.remoteFile(name: "report (1).pdf")
        elsewhere.folder = "/"
        remote.held.value = [filed, elsewhere]

        let clash = try #require(try await manager.clash(of: ["report.pdf"], inFolder: "Family"))
        #expect(clash.replaced.map(\.id) == [filed.id] && clash.keepBoth == ["report (1).pdf"])
        #expect(try await manager.clash(of: ["report.pdf"], inFolder: "/") == nil)
    }

    @Test func clash_OneFileOfALivePhoto_ReplacesTheWholeItem() async throws {
        let group = UUID()
        let files = ["IMG_1.HEIC", "IMG_1.MOV"].map { name in
            var file = RemoteFile(
                id: UUID(), name: name, contentType: name.hasSuffix("MOV") ? "video/quicktime" : "image/heic",
                sizeBytes: 1, sha256: Data(), uploadedAt: Sample.now, groupID: group)
            file.folder = "/"
            return file
        }
        remote.held.value = files

        let clash = try #require(try await manager.clash(of: ["img_1.heic"], inFolder: "/"))
        #expect(Set(clash.replaced.map(\.id)) == Set(files.map(\.id)))
    }

    @Test func copyOfFile_Picked_KeepsItsNameAndTheOriginal() async throws {
        let original = ids.url.appending(path: "report.pdf")
        try FileManager.default.createDirectory(at: ids.url, withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: original)

        let copy = try await manager.copy(ofFile: original)

        #expect(copy.name == "report.pdf" && copy.takenAt == nil && copy.folder == nil)
        #expect(copy.url != original && FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: copy.url) == Data("pdf".utf8))
    }

    @Test func copyOfFile_NotThere_KeepsNoCopy() async throws {
        await #expect(throws: SanctuaryError.deviceStorage) {
            try await manager.copy(ofFile: ids.url.appending(path: "missing"))
        }
        #expect(folder.fileCount == 0)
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

    @Test func upload_Picked_SendsItsDateAndTheWiFiRule() async throws {
        rule.unmetered.value = true
        let sent = Shared<FileToUpload?>(nil)
        let working = remote.uploadAnswer.value
        remote.uploadAnswer.value = { file, checksum in
            sent.value = file
            return try working(file, checksum)
        }
        var file = try picked()
        file.takenAt = Date(timeIntervalSince1970: 5)
        _ = try await manager.upload(file) { _ in }
        #expect(sent.value?.takenAt == file.takenAt && sent.value?.unmeteredOnly == true)
    }

    @Test func download_HeldBack_AsksForNothing() async {
        rule.held.value = true
        #expect(await manager.isHeldBack())
        await #expect(throws: SanctuaryError.wifiRequired) { try await manager.download(Sample.remoteFile()) }
        #expect(remote.downloadedUnmetered.value.isEmpty && folder.fileCount == 0)
    }

    @Test(arguments: [(false, SanctuaryError.unreachable), (true, SanctuaryError.wifiRequired)])
    func download_ConnectionLost_SaysWhichItWas(wifiGone: Bool, expected: SanctuaryError) async {
        rule.unmetered.value = true
        // Wi-Fi goes while the file is on its way.
        let failing = FailingDownload(rule: rule, wifiGone: wifiGone)
        let manager = DefaultBackupManager(
            accessTokens: FakeAccess(), checksums: DefaultChecksumEngine(files: local) { TestSha256() },
            remoteFiles: failing, localFiles: local,
            uploader: DefaultUploadEngine(remoteFiles: remote, localFiles: local), rule: rule,
            photos: FakePhotos(), uploadIds: DiskUploadIdAccessor(file: ids.url.appending(path: "ids")), thumbnails: NoThumbnails(),
            cache: DiskChecksumCacheAccessor(file: ids.url.appending(path: "checksums")), vaults: PlainVaults(files: local),
            library: DefaultLibraryEngine(
                accessTokens: FakeAccess(), accounts: TestLibrary.account(), remoteFiles: failing,
                store: TestLibrary.store(), vaults: PlainVaults(files: local)))
        await #expect(throws: expected) { try await manager.download(Sample.remoteFile()) }
        #expect(failing.unmetered.value == [true] && folder.fileCount == 0)
    }

    @Test func download_Fails_LeavesNothingBehind() async {
        remote.content.value = .failure(.fileNotFound)
        await #expect(throws: SanctuaryError.fileNotFound) { try await manager.download(Sample.remoteFile()) }
        #expect(folder.fileCount == 0)
    }
}

/// Loses the connection during a download, leaving Wi-Fi only holding transfers back or not.
private final class FailingDownload: RemoteFileAccessor {
    func changes(list: String?, after: Int64, on server: URL, accessToken: String) async throws -> FileChanges {
        throw SanctuaryError.unreachable
    }
    func folders(on server: URL, accessToken: String) async throws -> [String]? { nil }
    func storedFolders(on server: URL, accessToken: String) async throws -> [StoredFolder] { [] }
    func deleteFolder(id: UUID, on server: URL, accessToken: String) async throws {}
    func deleteThumbnail(of id: UUID, on server: URL, accessToken: String) async throws {  }
    func uploadThumbnail(
        _ picture: SealedRecord, sha256: Data, of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws {}
    func thumbnail(of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool) async throws -> SealedRecord? { nil }
    let rule: FakeRule
    let wifiGone: Bool
    let unmetered = Shared<[Bool]>([])

    init(rule: FakeRule, wifiGone: Bool) {
        self.rule = rule
        self.wifiGone = wifiGone
    }

    func download(
        id: UUID, from server: URL, accessToken: String, to destination: URL, unmeteredOnly: Bool
    ) async throws {
        unmetered.change { $0.append(unmeteredOnly) }
        rule.held.value = wifiGone
        throw SanctuaryError.unreachable
    }

    private var unused: SanctuaryError { .fileNotFound }
    func upload(
        _ file: FileToUpload, from offset: Int64, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile { throw unused }
    func uploadOffset(of id: UUID, on server: URL, accessToken: String) async throws -> Int64 { throw unused }
    func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage { throw unused }
    func listDeleted(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        throw unused
    }
    func delete(id: UUID, from server: URL, accessToken: String) async throws { throw unused }
    func restore(id: UUID, on server: URL, accessToken: String) async throws { throw unused }
    func erase(id: UUID, from server: URL, accessToken: String) async throws { throw unused }
    func emptyDeleted(on server: URL, accessToken: String) async throws { throw unused }
}
