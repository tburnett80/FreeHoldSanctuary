import Foundation
import SanctuaryCore
import Testing

@testable import SanctuaryScreenModels

private let server = URL(string: "https://freehold.test")!

private func remoteFile(_ name: String = "a.txt", id: UUID = UUID()) -> RemoteFile {
    RemoteFile(id: id, name: name, contentType: "text/plain", sizeBytes: 5, sha256: Data(), uploadedAt: Date())
}

@MainActor
private final class FakeAccountManager: AccountManager {
    nonisolated let stored: Result<URL?, SanctuaryError>
    var answer: Result<URL, SanctuaryError> = .success(server)
    var asked: [String] = []
    var signOuts = 0

    init(_ stored: Result<URL?, SanctuaryError> = .success(nil)) { self.stored = stored }

    nonisolated func currentServer() throws -> URL? { try stored.get() }
    func signIn(to serverAddress: String) async throws -> URL {
        asked.append(serverAddress)
        return try answer.get()
    }
    func signOut() async throws { signOuts += 1 }
}

@MainActor
private final class FakeBackupManager: BackupManager {
    var stored: Result<[RemoteFile], SanctuaryError> = .success([])
    var uploadError: SanctuaryError?
    var downloadError: SanctuaryError?
    var uploaded: [UUID] = []
    var duringUpload: () async -> Void = {}
    nonisolated let discarded = AsyncStream<URL>.makeStream()

    func files() async throws -> [RemoteFile] { try stored.get() }
    func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> RemoteFile {
        uploaded.append(file.id)
        progress(0.5)
        progress(0.25)
        await duringUpload()
        if let uploadError { throw uploadError }
        return remoteFile(file.name, id: file.id)
    }
    func download(_ file: RemoteFile) async throws -> URL {
        if let downloadError { throw downloadError }
        return URL(fileURLWithPath: "/tmp/\(file.id)/\(file.name)")
    }
    nonisolated func discard(_ copy: URL) { discarded.continuation.yield(copy) }

    func allDiscarded() async -> [URL] {
        discarded.continuation.finish()
        var copies: [URL] = []
        for await copy in discarded.stream { copies.append(copy) }
        return copies
    }
}

@MainActor
@Suite struct AppModelTests {
    @Test func start_WithAccount_IsSignedIn() {
        #expect(AppModel(accounts: FakeAccountManager(.success(server))).server == server)
        let broken = AppModel(accounts: FakeAccountManager(.failure(.secureStorage)))
        #expect(broken.server == nil && broken.message != nil)
    }

    @Test func signIn_WithoutAddress_DoesNothing() async {
        let accounts = FakeAccountManager()
        let model = AppModel(accounts: accounts)
        model.serverAddress = "  "
        #expect(!model.canSignIn)
        await model.signIn()
        #expect(accounts.asked.isEmpty)
    }

    @Test func signIn_FailsThenSucceeds_ShowsAndClearsTheMessage() async {
        let accounts = FakeAccountManager()
        let model = AppModel(accounts: accounts)
        model.serverAddress = "freehold.test"
        accounts.answer = .failure(.unreachable)
        await model.signIn()
        #expect(model.server == nil && model.message != nil && !model.isWorking)

        accounts.answer = .success(server)
        await model.signIn()
        #expect(model.server == server && model.message == nil)
    }

    @Test func signIn_Cancelled_SaysNothing() async {
        let accounts = FakeAccountManager()
        accounts.answer = .failure(.signInCancelled)
        let model = AppModel(accounts: accounts)
        model.serverAddress = "freehold.test"
        await model.signIn()
        #expect(model.message == nil && model.canSignIn)
    }

    @Test func signOutOrExpired_Always_KeepsTheAddress() async {
        let accounts = FakeAccountManager(.success(server))
        let model = AppModel(accounts: accounts)
        await model.signOut()
        #expect(model.server == nil && model.serverAddress == "https://freehold.test" && model.message == nil)
        #expect(accounts.signOuts == 1)

        let expired = AppModel(accounts: accounts)
        expired.signInExpired()
        #expect(expired.server == nil && expired.serverAddress == "https://freehold.test")
        #expect(expired.message == errorText(for: SanctuaryError.signInExpired))
    }
}

@MainActor
@Suite struct FilesModelTests {
    private let backup = FakeBackupManager()
    private let picked = FileToUpload(url: URL(fileURLWithPath: "/tmp/x/a.txt"), name: "a.txt", contentType: "x")

    private func model(onExpired: @escaping @MainActor () -> Void = {}) -> FilesModel {
        FilesModel(backup: backup, onSignInExpired: onExpired)
    }

    @Test func load_FailsAfterSuccess_KeepsTheListAndSaysSo() async {
        let model = model()
        backup.stored = .success([remoteFile()])
        await model.load()
        backup.stored = .failure(.unreachable)
        await model.load()
        #expect(model.files.count == 1 && model.message != nil && !model.isLoading)
    }

    @Test func load_SignInExpired_GoesBackToSigningIn() async {
        var expired = false
        let model = model { expired = true }
        backup.stored = .failure(.signInExpired)
        await model.load()
        #expect(expired && model.message == nil)
    }

    @Test func upload_Succeeds_IsListedFirst() async {
        let model = model()
        backup.stored = .success([remoteFile("old")])
        await model.load()
        backup.duringUpload = { [backup] in
            #expect(!model.canUpload && model.isSending)
            // A second pick must not start while one is running.
            await model.uploadPicked { Issue.record("Picked twice."); return nil }
            #expect(backup.uploaded.count == 1)
            while model.upload != .sending(self.picked, fraction: 0.5) { await Task.yield() }
        }
        await model.uploadPicked { self.picked }
        #expect(model.files.map(\.name) == ["a.txt", "old"] && model.canUpload)
    }

    @Test func upload_FailsThenRetried_UsesTheSameFile() async {
        let model = model()
        backup.uploadError = .unreachable
        await model.uploadPicked { self.picked }
        #expect(model.upload == .failed(picked) && model.message != nil && !model.isSending)

        backup.uploadError = nil
        await model.retryUpload()
        #expect(backup.uploaded == [picked.id, picked.id])
        #expect(model.upload == .none && model.files.map(\.id) == [picked.id])
        await model.retryUpload()
        #expect(backup.uploaded.count == 2)
    }

    @Test func upload_FailedAndDiscarded_RemovesTheCopy() async {
        let model = model()
        backup.uploadError = .fileTooLarge(limitBytes: 1_073_741_824)
        await model.uploadPicked { self.picked }
        #expect(model.message?.contains("1 GB") == true)
        model.discardUpload()
        model.discardUpload()
        #expect(model.canUpload)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test func upload_NothingUsablePicked_SaysSo() async {
        let model = model()
        await model.uploadPicked { nil }
        #expect(model.canUpload && model.message != nil)
        model.message = nil
        await model.uploadPicked { throw CancellationError() }
        #expect(model.canUpload && model.message == nil && backup.uploaded.isEmpty)
    }

    @Test func download_DoneWith_RemovesTheCopy() async {
        let model = model()
        let file = remoteFile()
        await model.download(file)
        let copy = model.download!.copy
        #expect(model.download?.id == file.id && model.downloading == nil)
        model.download = nil
        #expect(await backup.allDiscarded() == [copy])
    }

    @Test func download_Damaged_SaysSo() async {
        let model = model()
        backup.downloadError = .downloadDamaged
        await model.download(remoteFile())
        #expect(model.download == nil && model.message != nil && model.downloading == nil)
    }
}

@Suite struct ErrorTextTests {
    @Test func errorText_EveryProblem_HasItsOwnMessage() {
        let errors: [any Error] = [
            SanctuaryError.invalidServerAddress, SanctuaryError.httpsRequired, SanctuaryError.unreachable,
            SanctuaryError.notAFreeHoldServer, SanctuaryError.signInProviderInvalid, SanctuaryError.signInFailed,
            SanctuaryError.signInExpired, SanctuaryError.fileTooLarge(limitBytes: nil),
            SanctuaryError.userLimitReached(limitBytes: nil), SanctuaryError.userLimitReached(limitBytes: 1),
            SanctuaryError.serverStorageFull, SanctuaryError.uploadDamaged, SanctuaryError.downloadDamaged,
            SanctuaryError.fileNotFound, SanctuaryError.serverFailed(status: 500), SanctuaryError.deviceStorage,
            SanctuaryError.secureStorage, URLError(.badURL),
        ]
        let texts = errors.compactMap { errorText(for: $0) }
        #expect(Set(texts).count == errors.count)
        #expect(errorText(for: SanctuaryError.signInCancelled) == nil)
        #expect(errorText(for: CancellationError()) == nil)
    }
}
