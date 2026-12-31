import Foundation
import SanctuaryCore
import Testing

@testable import SanctuaryScreenModels

private let server = URL(string: "https://freehold.test")!

private func remoteFile(
    _ name: String = "a.txt", id: UUID = UUID(), group: UUID? = nil, month: String? = nil,
    erased: Bool = false
) -> RemoteFile {
    RemoteFile(
        id: id, name: name, contentType: name.hasSuffix(".mov") ? "video/quicktime" : "text/plain", sizeBytes: 5,
        sha256: Data(), uploadedAt: Date(),
        takenMonth: month, groupID: group, eraseAt: erased ? Date() : nil)
}

private let group = UUID()

@MainActor
private final class FakeAccountManager: AccountManager {
    nonisolated let stored: Result<URL?, SanctuaryError>
    var answer: Result<URL, SanctuaryError> = .success(server)
    var asked: [String] = []
    var signOuts = 0

    init(_ stored: Result<URL?, SanctuaryError> = .success(nil)) { self.stored = stored }

    nonisolated func currentServer() throws -> URL? { try stored.get() }
    nonisolated func currentUser() throws -> String? {
        _ = try stored.get()
        return "tim"
    }
    func signIn(to serverAddress: String) async throws -> URL {
        asked.append(serverAddress)
        return try answer.get()
    }
    func signOut() async throws { signOuts += 1 }
    nonisolated(unsafe) var settingUp = false
    nonisolated func isSettingUp() -> Bool { settingUp }
    nonisolated func finishSetup() { settingUp = false }
}

@MainActor
private final class FakeBackupManager: BackupManager {
    var stored: Result<[RemoteFile], SanctuaryError> = .success([])
    var uploadError: SanctuaryError?
    var downloadError: SanctuaryError?
    /// A file that arrives damaged.
    var damaged: String?
    var uploaded: [UUID] = []
    var dates: [Date?] = []
    var duringUpload: () async -> Void = {}
    nonisolated let discarded = AsyncStream<URL>.makeStream()

    func files() async throws -> [RemoteFile] { try stored.get() }
    func savedFiles() async -> (files: [RemoteFile], asOf: Date)? { nil }
    func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> RemoteFile {
        uploaded.append(file.id)
        sentFolders.append(file.folder)
        sentNames.append(file.name)
        dates.append(file.takenAt)
        groups.append(file.groupID)
        progress(0.5)
        progress(0.25)
        await duringUpload()
        if let uploadError { throw uploadError }
        return remoteFile(file.name, id: file.id, month: file.takenAt == nil ? nil : "1970-01")
    }
    func download(_ file: RemoteFile) async throws -> URL {
        if let downloadError { throw downloadError }
        if file.name == damaged { throw SanctuaryError.downloadDamaged }
        return URL(fileURLWithPath: "/tmp/\(file.id)/\(file.name)")
    }
    /// Answers, one for each look at the connection. False when they run out.
    var held: [Bool] = []
    func isHeldBack() async -> Bool { held.isEmpty ? false : held.removeFirst() }
    /// What Photos gives for an item, and what the server already has, by name.
    var library: [String: [FileToUpload]] = [:]
    var already: [String: RemoteFile] = [:]
    var groups: [UUID?] = []
    var originalsError: SanctuaryError?
    func originals(ofItem id: String) async throws -> [FileToUpload] {
        if let originalsError { throw originalsError }
        return library[id] ?? []
    }
    func existing(_ file: FileToUpload) async throws -> RemoteFile? { already[file.name] }
    var copyError: SanctuaryError?
    func copy(ofFile url: URL) async throws -> FileToUpload {
        if let copyError { throw copyError }
        return FileToUpload(url: url, name: url.lastPathComponent, contentType: "application/pdf")
    }
    var folderList: Result<[String]?, SanctuaryError> = .success(nil)
    var sentFolders: [String?] = []
    func folders() async throws -> [String]? { try folderList.get() }
    /// What is taken in the folder, and what was asked about.
    var nameClash: NameClash?
    var clashError: SanctuaryError?
    var askedNames: [[String]] = []
    var sentNames: [String] = []
    var deleted: [String] = []
    var deleteError: SanctuaryError?
    func clash(of names: [String], inFolder folder: String) async throws -> NameClash? {
        askedNames.append(names)
        if let clashError { throw clashError }
        return nameClash
    }
    func delete(_ files: [RemoteFile]) async throws {
        if let deleteError { throw deleteError }
        deleted += files.map(\.name)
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
private final class OnlyAccess: PhotoLibraryAccessor {
    var allowed: PhotoAccess
    /// What the user answers, when asked.
    var answer: PhotoAccess
    init(_ allowed: PhotoAccess, answer: PhotoAccess = .denied) {
        self.allowed = allowed
        self.answer = answer
    }
    nonisolated func access() -> PhotoAccess { MainActor.assumeIsolated { allowed } }
    func requestAccess() async -> PhotoAccess {
        allowed = answer
        return answer
    }
    func items() async throws -> [PhotoItem] { [] }
    func items(ids: [String]) async throws -> [PhotoItem] { [] }
    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws {}
    func add(_ resources: [RestoredResource], takenAt: Date?) async throws -> String? { nil }
    func thumbnail(ofItem id: String) async -> Data? { nil }
    func remove(ids: [String]) async throws {}
}

@MainActor
@Suite struct AppModelTests {
    @Test func signOut_Always_EndsTheWorkFirst() async {
        let model = AppModel(accounts: FakeAccountManager(.success(server)))
        var signedInWhenTold: Bool?
        model.willSignOut = { signedInWhenTold = model.server != nil }

        await model.signOut()

        #expect(signedInWhenTold == true && model.server == nil)
    }

    @Test func start_WithAccount_IsSignedIn() {
        #expect(AppModel(accounts: FakeAccountManager(.success(server))).server == server)
        #expect(AppModel(accounts: FakeAccountManager(.success(server))).userName() == "tim")
        #expect(AppModel(accounts: FakeAccountManager(.failure(.secureStorage))).userName() == nil)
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
@Suite struct TransferModelTests {
    private let backup = FakeBackupManager()
    private let picked = FileToUpload(url: URL(fileURLWithPath: "/tmp/x/a.txt"), name: "a.txt", contentType: "x")

    private func model(
        access: PhotoAccess = .full, answer: PhotoAccess = .denied,
        confirm: @escaping @MainActor () async throws -> Void = {},
        onExpired: @escaping @MainActor () -> Void = {}
    ) -> TransferModel {
        backup.library["p"] = [picked]
        return TransferModel(
            backup: backup, photos: OnlyAccess(access, answer: answer), confirm: confirm, onSignInExpired: onExpired
        ) {
            await Task.yield()
        }
    }

    @Test func upload_Succeeds_SaysWhereItIs() async {
        let model = model()
        backup.duringUpload = { [backup] in
            #expect(!model.canUpload && model.isSending)
            // A second pick must not start while one is running.
            await model.uploadPicked(libraryID: "p")
            #expect(backup.uploaded.count == 1)
            while model.upload != .sending(self.picked, fraction: 0.5) { await Task.yield() }
        }
        await model.uploadPicked(libraryID: "p")
        #expect(model.message?.contains("No date") == true && model.canUpload)
        backup.duringUpload = {}
        backup.library["known"] = [original("a.txt")]
        await model.uploadPicked(libraryID: "known")
        #expect(model.message?.contains("month it was taken") == true)
    }

    @Test func upload_AccountRefused_ShowsNoMessageAndAsksAgain() async {
        var asked = 0
        backup.library["p"] = [picked]
        let model = TransferModel(
            backup: backup, photos: OnlyAccess(.full, answer: .full),
            confirm: { throw SanctuaryError.accountRemoved }, onAccountChanged: { asked += 1 }, onSignInExpired: {})

        await model.uploadPicked(libraryID: "p")
        await model.sendPicked(as: "", to: "")

        #expect(model.message == nil && asked == 1)
    }

    @Test func upload_ServerNotYetAsked_SendsNothing() async {
        let model = model(confirm: { throw SanctuaryError.unreachable })
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded.isEmpty && model.message != nil)
    }

    @Test func upload_SignInExpired_GoesBackToSigningIn() async {
        var expired = false
        let model = model(onExpired: { expired = true })
        backup.uploadError = .signInExpired
        await model.uploadPicked(libraryID: "p")
        #expect(expired && model.message == nil)
    }

    @Test func upload_FailsThenRetried_UsesTheSameFile() async {
        let model = model()
        backup.uploadError = .unreachable
        await model.uploadPicked(libraryID: "p")
        #expect(model.upload == .failed(picked) && model.message != nil && !model.isSending)

        backup.uploadError = nil
        await model.retryUpload()
        #expect(backup.uploaded == [picked.id, picked.id])
        #expect(model.upload == .none)
        await model.retryUpload()
        #expect(backup.uploaded.count == 2)
    }

    @Test func upload_FailedAndDiscarded_RemovesTheCopy() async {
        let model = model()
        backup.uploadError = .fileTooLarge(limitBytes: 1_073_741_824)
        await model.uploadPicked(libraryID: "p")
        #expect(model.message?.contains("1 GB") == true)
        model.discardUpload()
        model.discardUpload()
        #expect(model.canUpload)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test func upload_OriginalsNotReadable_SendsNothing() async {
        let model = model()
        backup.originalsError = .photoUnavailable
        await model.uploadPicked(libraryID: "p")
        #expect(model.canUpload && model.message != nil && backup.uploaded.isEmpty)
    }

    private func original(_ name: String) -> FileToUpload {
        FileToUpload(
            url: URL(fileURLWithPath: "/tmp/\(name)/\(name)"), name: name, contentType: "x",
            takenAt: Date(timeIntervalSince1970: 1))
    }

    @Test func upload_SeenInPhotos_SendsTheOriginals() async {
        let model = model()
        let files = [original("IMG_1.HEIC"), original("IMG_1.MOV")]
        backup.library["a"] = files
        await model.uploadPicked(libraryID: "a")
        #expect(backup.uploaded == files.map(\.id))
        #expect(model.message?.hasPrefix("IMG_1.HEIC is backed up, under the month") == true)
    }

    @Test(arguments: [PhotoAccess.denied, .notAsked])
    func upload_PhotosNotAllowed_SendsNothingAndSaysWhy(access: PhotoAccess) async {
        let model = model(access: access)
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded.isEmpty && model.canUpload && model.needsAccess == nil)
        #expect(model.message?.contains("not allowed to see your photos") == true)
    }

    @Test func upload_NeverAskedAndAllowed_SendsTheOriginals() async {
        let model = model(access: .notAsked, answer: .full)
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded == [picked.id])
    }

    @Test func upload_NotAmongTheAllowed_AsksAndSendsOnceChosen() async {
        let model = model(access: .limited)
        await model.uploadPicked(libraryID: "a")
        #expect(model.needsAccess == "a" && model.message == nil && model.canUpload && backup.uploaded.isEmpty)

        await model.allowAndUpload("a") { [backup, picked] in backup.library["a"] = [picked] }
        #expect(model.needsAccess == nil && backup.uploaded == [picked.id])
    }

    @Test func upload_StillNotAllowedAfterChoosing_SendsNothingAndSaysWhy() async {
        let model = model(access: .limited)
        await model.uploadPicked(libraryID: "a")
        await model.allowAndUpload("a") {}
        #expect(backup.uploaded.isEmpty && model.needsAccess == nil && model.canUpload)
        #expect(model.message?.contains("Nothing was uploaded") == true)
    }

    @Test(arguments: [(PhotoAccess.full, String?.some("a")), (.limited, nil)])
    func upload_ItemThatCannotBeAllowed_SendsNothing(access: PhotoAccess, id: String?) async {
        let model = model(access: access)
        await model.uploadPicked(libraryID: id)
        #expect(backup.uploaded.isEmpty && model.needsAccess == nil)
        #expect(model.message?.contains("Nothing was uploaded") == true)
    }

    @Test func allowAndUpload_WhileSending_ShowsNothing() async {
        let model = model()
        backup.duringUpload = {
            await model.allowAndUpload("a") { Issue.record("Asked while sending.") }
        }
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded == [picked.id])
    }

    @Test func upload_AlreadyThere_IsNotSentAndSaysSo() async {
        let model = model()
        backup.already["a.txt"] = remoteFile()
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded.isEmpty && model.upload == .none)
        #expect(model.message?.contains("already backed up") == true)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test func upload_InRecentlyDeleted_IsNotSentAndSaysWhere() async {
        let model = model()
        backup.already["a.txt"] = remoteFile(erased: true)
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded.isEmpty && model.message?.contains("Recently deleted") == true)
    }

    @Test func upload_HalfOfALivePhotoThere_SendsTheOtherIntoItsGroup() async {
        let model = model()
        backup.library["a"] = [original("IMG_1.HEIC"), original("IMG_1.MOV")]
        backup.already["IMG_1.HEIC"] = remoteFile(group: group)
        await model.uploadPicked(libraryID: "a")
        #expect(backup.groups == [group])
    }

    @Test func upload_SecondPartFails_RetriesOnlyThatOne() async {
        let model = model()
        let files = [original("IMG_1.HEIC"), original("IMG_1.MOV")]
        backup.library["a"] = files
        backup.duringUpload = { [backup] in
            backup.uploadError = backup.uploaded.count == 2 ? .serverStorageFull : nil
        }
        await model.uploadPicked(libraryID: "a")
        #expect(model.upload == .failed(files[1]))

        backup.duringUpload = {}
        backup.uploadError = nil
        await model.retryUpload()
        #expect(backup.uploaded == [files[0].id, files[1].id, files[1].id] && model.upload == .none)
    }

    @Test func upload_WithoutWiFi_WaitsAndThenGoes() async {
        let model = model()
        backup.held = [true, true, false]
        await model.uploadPicked(libraryID: "p")
        #expect(backup.held.isEmpty && backup.uploaded == [picked.id] && model.upload == .none)
    }

    @Test func upload_GivenUpWhileWaiting_IsNotSent() async {
        let model = model()
        backup.held = Array(repeating: true, count: 10_000)
        let sending = Task { await model.uploadPicked(libraryID: "p") }
        while model.upload != .waitingForWiFi(picked) { await Task.yield() }
        #expect(!model.isSending && !model.canUpload)
        model.discardUpload()
        await sending.value
        #expect(model.upload == .none && backup.uploaded.isEmpty)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test func upload_WiFiLostOnTheWay_WaitsAndGoesOn() async {
        let model = model()
        backup.uploadError = .unreachable
        // There at the start, gone when the upload fails, and back after one wait.
        backup.held = [false, true, true, false]
        backup.duringUpload = { [backup] in
            if backup.uploaded.count == 2 { backup.uploadError = nil }
        }
        await model.uploadPicked(libraryID: "p")
        #expect(backup.uploaded == [picked.id, picked.id] && model.upload == .none)
    }

    @Test func upload_ServerWithFolders_AsksWhereAndSendsThere() async {
        let model = model()
        backup.folderList = .success(["/", "2026/12", "Family"])
        backup.library["a"] = [original("IMG_1.HEIC"), original("IMG_1.MOV")]
        await model.uploadPicked(libraryID: "a")
        #expect(model.upload == .choosingFolder && !model.canUpload && !model.isSending)
        #expect(model.choice?.name == "IMG_1.HEIC" && model.choice?.folder == "/")
        #expect(model.choice?.folders == ["2026/12", "Family"])
        #expect(backup.uploaded.isEmpty)

        await model.sendPicked(as: "Beach", to: " Family/Scans/ ")
        #expect(backup.sentFolders == ["Family/Scans", "Family/Scans"] && model.choice == nil)
        #expect(backup.sentNames == ["Beach.HEIC", "Beach.MOV"])
        #expect(model.message == "Beach.HEIC is backed up, in Family/Scans.")
    }

    @Test func uploadFile_Picked_AsksWhereAndSendsIt() async {
        let model = model()
        backup.folderList = .success(["Family"])
        await model.uploadFile(at: URL(fileURLWithPath: "/tmp/report.pdf"), openFolder: "Family")
        #expect(model.choice?.name == "report.pdf" && model.choice?.folder == "Family" && backup.uploaded.isEmpty)
        await model.sendPicked(as: "Taxes", to: "Family")
        #expect(backup.sentNames == ["Taxes.pdf"] && model.message == "Taxes.pdf is backed up, in Family.")
    }

    @Test func uploadFile_CannotBeRead_SaysSo() async {
        let model = model()
        backup.copyError = .deviceStorage
        await model.uploadFile(at: URL(fileURLWithPath: "/tmp/report.pdf"))
        #expect(model.upload == .none && model.message != nil && backup.uploaded.isEmpty)
    }

    @Test func upload_FolderShown_IsWhereItGoesUnlessChanged() async {
        let model = model()
        backup.folderList = .success(["Family"])
        await model.uploadPicked(libraryID: "p", openFolder: "Family")
        #expect(model.choice?.folder == "Family")
    }

    @Test(arguments: ["", "  ", "/"])
    func sendPicked_NoFolder_GoesToTheTop(folder: String) async {
        let model = model()
        backup.folderList = .success([])
        await model.uploadPicked(libraryID: "p")
        await model.sendPicked(as: "", to: folder)
        #expect(backup.sentFolders == ["/"] && backup.sentNames == ["a.txt"])
        #expect(model.message == "a.txt is backed up, at the top of the Library.")
        await model.sendPicked(as: "", to: folder)
        #expect(backup.uploaded.count == 1)
    }

    /// A picked item whose name is in the folder already, at the point of asking.
    private func taken() async -> TransferModel {
        let model = model()
        backup.folderList = .success(["Family"])
        backup.nameClash = NameClash(replaced: [remoteFile("A.TXT")], keepBoth: ["a (1).txt"])
        await model.uploadPicked(libraryID: "p")
        await model.sendPicked(as: "a.txt", to: "Family")
        return model
    }

    @Test func sendPicked_NameTaken_AsksBeforeSendingAnything() async {
        let model = await taken()
        #expect(model.upload == .nameTaken && backup.uploaded.isEmpty && !model.canUpload && !model.isSending)
        #expect(model.takenName == .init(name: "a.txt", folder: "Family", keepBoth: "a (1).txt"))
    }

    @Test func replace_NameTaken_SendsAndThenDeletesTheOldOne() async {
        let model = await taken()
        backup.duringUpload = { [backup] in #expect(backup.deleted.isEmpty) }
        await model.replace()
        #expect(backup.sentNames == ["a.txt"] && backup.deleted == ["A.TXT"])
        #expect(model.upload == .none && model.takenName == nil)
        #expect(model.message == "a.txt is backed up, in Family.")
    }

    @Test func replace_UploadFails_DeletesNothing() async {
        let model = await taken()
        backup.uploadError = .serverFailed(status: 500)
        await model.replace()
        #expect(backup.deleted.isEmpty)
        backup.uploadError = nil
        await model.retryUpload()
        #expect(backup.deleted == ["A.TXT"])
    }

    @Test func replace_OldOneCannotBeDeleted_SaysSo() async {
        let model = await taken()
        backup.deleteError = .unreachable
        await model.replace()
        #expect(model.upload == .none && model.message?.contains("could not be moved") == true)
    }

    @Test func keepBoth_NameTaken_SendsUnderTheNumberedName() async {
        let model = await taken()
        await model.keepBoth()
        #expect(backup.sentNames == ["a (1).txt"] && backup.deleted.isEmpty)
        #expect(model.message == "a (1).txt is backed up, in Family.")
    }

    @Test func cancelTakenName_SendsNothingAndKeepsNoCopy() async {
        let model = await taken()
        model.cancelTakenName()
        #expect(model.upload == .none && model.takenName == nil && backup.uploaded.isEmpty)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test func sendPicked_FolderCannotBeChecked_AsksAgain() async {
        let model = model()
        backup.folderList = .success([])
        await model.uploadPicked(libraryID: "p")
        backup.clashError = .unreachable
        await model.sendPicked(as: "b", to: "Family")
        #expect(model.upload == .choosingFolder && model.choice?.folder == "Family" && backup.uploaded.isEmpty)
        #expect(model.choice?.problem != nil && model.choice?.name == "b.txt")
    }

    @Test func cancelChoice_SendsNothingAndKeepsNoCopy() async {
        let model = model()
        backup.folderList = .success([])
        await model.uploadPicked(libraryID: "p")
        model.cancelChoice()
        model.cancelChoice()
        #expect(model.upload == .none && model.choice == nil && backup.uploaded.isEmpty)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    @Test(arguments: [SanctuaryError.invalidFolder, .folderUnavailable])
    func upload_FolderRefused_AsksAgainAndSaysWhy(error: SanctuaryError) async {
        let model = model()
        backup.folderList = .success([])
        await model.uploadPicked(libraryID: "p")
        backup.uploadError = error
        await model.sendPicked(as: "", to: ".bad")
        #expect(model.upload == .choosingFolder && model.choice?.problem == errorText(for: error))
        #expect(model.message == nil)

        backup.uploadError = nil
        await model.sendPicked(as: "", to: "Good")
        #expect(model.upload == .none && backup.sentFolders == [".bad", "Good"])
    }

    @Test func upload_AlreadyThereInAFolder_DoesNotAskAndSaysWhere() async {
        let model = model()
        backup.folderList = .success([])
        backup.already["a.txt"] = RemoteFile(
            id: UUID(), name: "a.txt", contentType: "x", sizeBytes: 5, sha256: Data(), uploadedAt: Date(),
            folder: "Family")
        await model.uploadPicked(libraryID: "p")
        #expect(model.choice == nil && backup.uploaded.isEmpty)
        #expect(model.message == "a.txt is already backed up, in Family, so it was not sent again.")
    }

    @Test func upload_FoldersCannotBeRead_SendsNothingAndKeepsNoCopy() async {
        let model = model()
        backup.folderList = .failure(.unreachable)
        await model.uploadPicked(libraryID: "p")
        #expect(model.upload == .none && model.message != nil && backup.uploaded.isEmpty)
        #expect(await backup.allDiscarded() == [picked.url])
    }

    private let livePhoto = BackedUpItem.grouping([
        remoteFile("a.heic", group: group), remoteFile("a.mov", group: group),
    ])[0]

    @Test func save_DoneWith_RemovesEveryCopy() async {
        let model = model()
        await model.save(livePhoto)
        let copies = model.download!.copies
        #expect(copies.map(\.lastPathComponent).sorted() == ["a.heic", "a.mov"])
        #expect(model.download?.id == livePhoto.id && model.downloading == nil)
        model.download = nil
        #expect(await backup.allDiscarded() == copies)
    }

    @Test func save_OneFileDamaged_OffersNothingAndKeepsNoCopy() async {
        let model = model()
        backup.damaged = "a.mov"
        await model.save(livePhoto)
        #expect(model.download == nil && model.message != nil && model.downloading == nil)
        #expect(await backup.allDiscarded().count == 1)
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
            SanctuaryError.secureStorage, SanctuaryError.uploadInProgress,
            SanctuaryError.uploadOffsetMismatch(offset: 1), SanctuaryError.photoAccessDenied,
            SanctuaryError.photoUnavailable, SanctuaryError.wifiRequired, URLError(.badURL),
        ]
        let texts = errors.compactMap { errorText(for: $0) }
        #expect(Set(texts).count == errors.count)
        #expect(errorText(for: SanctuaryError.signInCancelled) == nil)
        #expect(errorText(for: CancellationError()) == nil)
    }
}
