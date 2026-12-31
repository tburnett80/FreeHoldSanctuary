import Foundation
import Testing

@testable import SanctuaryCore

final class FakePhotos: PhotoLibraryAccessor {
    let granted = Shared(PhotoAccess.full)
    let library = Shared<[PhotoItem]>([])
    /// Content by item and kind.
    let contents = Shared<[String: Data]>([:])
    let added = Shared<[(names: [String], kinds: [PhotoResource.Kind], takenAt: Date?)]>([])
    let exports = Shared(0)
    let unavailable = Shared<Set<String>>([])

    func access() -> PhotoAccess { granted.value }
    func requestAccess() async -> PhotoAccess { granted.value }
    func items() async throws -> [PhotoItem] { library.value }
    func items(ids: [String]) async throws -> [PhotoItem] { library.value.filter { ids.contains($0.id) } }

    let removed = Shared<[String]>([])
    let removeRefused = Shared(false)
    /// Items whose picture cannot be had.
    let pictureless = Shared<Set<String>>([])

    func thumbnail(ofItem id: String) async -> Data? {
        pictureless.value.contains(id) || !library.value.contains { $0.id == id } ? nil : Data("picture \(id)".utf8)
    }

    func remove(ids: [String]) async throws {
        if removeRefused.value { throw CancellationError() }
        removed.change { $0 += ids }
        library.change { $0.removeAll { ids.contains($0.id) } }
    }

    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws {
        if unavailable.value.contains(id) { throw SanctuaryError.photoUnavailable }
        exports.change { $0 += 1 }
        try contents.value["\(id) \(resource.kind.rawValue)"]!.write(to: destination)
    }

    func add(_ resources: [RestoredResource], takenAt: Date?) async throws -> String? {
        if unavailable.value.contains(resources[0].name) { throw SanctuaryError.photoUnavailable }
        added.change { $0.append((resources.map(\.name), resources.map(\.kind), takenAt)) }
        let id = "restored \(added.value.count)"
        var originals: [PhotoResource] = []
        for resource in resources {
            originals.append(PhotoResource(kind: resource.kind, name: resource.name, contentType: "image/heic"))
            let content = try Data(contentsOf: resource.url)
            contents.change { $0["\(id) \(resource.kind.rawValue)"] = content }
        }
        library.change { $0.append(PhotoItem(id: id, takenAt: takenAt, changedAt: takenAt, resources: originals)) }
        return id
    }

    /// Adds an item with a photo and, for a Live Photo, its video.
    func take(_ id: String, at time: Double, live: Bool = false, video: Bool = false) {
        var resources = [
            PhotoResource(
                kind: video ? .video : .photo, name: "\(id).\(video ? "mov" : "heic")",
                contentType: video ? "video/quicktime" : "image/heic")
        ]
        if live {
            resources.append(PhotoResource(kind: .pairedVideo, name: "\(id).mov", contentType: "video/quicktime"))
        }
        for resource in resources {
            contents.change { $0["\(id) \(resource.kind.rawValue)"] = Data("\(id) \(resource.kind)".utf8) }
        }
        let takenAt = Date(timeIntervalSince1970: time)
        library.change { $0.append(PhotoItem(id: id, takenAt: takenAt, changedAt: takenAt, resources: resources)) }
    }
}

final class FakeServer: RemoteFileAccessor {
    let stored = Shared<[(file: RemoteFile, content: Data)]>([])
    let sent = Shared<[FileToUpload]>([])
    let failures = Shared<[String: SanctuaryError]>([:])
    let damaged = Shared<Set<String>>([])
    let undeletable = Shared<Set<String>>([])
    /// Errors thrown once each, before anything else happens.
    let passing = Shared<[SanctuaryError]>([])
    let tries = Shared(0)
    /// What has arrived of uploads that were cut off.
    let partial = Shared<[UUID: Data]>([:])
    /// File names whose next upload is cut off after this many bytes.
    let cutOff = Shared<[String: Int]>([:])
    let offsets = Shared<[Int64]>([])
    let afterCutOff = Shared<SanctuaryError?>(nil)

    func uploadOffset(of id: UUID, on server: URL, accessToken: String) async throws -> Int64 {
        Int64(partial.value[id]?.count ?? 0)
    }
    let bin = Shared<[(file: RemoteFile, content: Data)]>([])
    /// Off is a server from before thumbnails.
    let keepsThumbnails = Shared(false)
    let pictures = Shared<[UUID: SealedRecord]>([:])
    let pictureRefused = Shared<SanctuaryError?>(nil)
    let picturesAsked = Shared<[Bool]>([])
    let picturesSent = Shared<[Bool]>([])
    let folderList = Shared<[String]?>(nil)
    let storedFolderList = Shared<[StoredFolder]>([])
    let deletedFolders = Shared<[UUID]>([])
    let savedFolders = Shared<[(id: UUID, path: String?, sealed: SealedRecord?)]>([])
    let refiled = Shared<[(id: UUID, name: String?, folder: String?, sealed: SealedRecord?)]>([])
    func saveFolder(id: UUID, path: String?, sealed: SealedRecord?, on server: URL, accessToken: String) async throws {
        savedFolders.change { $0.append((id, path, sealed)) }
    }
    func setDetails(
        of id: UUID, name: String?, folder: String?, sealed: SealedRecord?, on server: URL, accessToken: String
    ) async throws {
        refiled.change { $0.append((id, name, folder, sealed)) }
    }
    func storedFolders(on server: URL, accessToken: String) async throws -> [StoredFolder] { storedFolderList.value }
    func deleteFolder(id: UUID, on server: URL, accessToken: String) async throws { deletedFolders.change { $0.append(id) } }
    let log = ChangeLog()

    func changes(list: String?, after: Int64, on server: URL, accessToken: String) async throws -> FileChanges {
        // As the server lists them now.
        var live: [RemoteFile] = []
        for var file in stored.value.map(\.file) {
            if keepsThumbnails.value { file.hasThumbnail = pictures.value[file.id] != nil }
            live.append(file)
        }
        let deleted = try await listDeleted(after: nil, on: server, accessToken: accessToken).files
        return try log.changes(live: live, deleted: deleted, list: list, after: after)
    }

    func folders(on server: URL, accessToken: String) async throws -> [String]? { folderList.value }

    func deleteThumbnail(of id: UUID, on server: URL, accessToken: String) async throws { pictures.change { $0[id] = nil } }
    func uploadThumbnail(
        _ picture: SealedRecord, sha256: Data, of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws {
        if let error = pictureRefused.value { throw error }
        pictures.change { $0[id] = picture }
        picturesSent.change { $0.append(unmeteredOnly) }
    }

    func thumbnail(of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool) async throws -> SealedRecord? {
        picturesAsked.change { $0.append(unmeteredOnly) }
        if let error = pictureRefused.value { throw error }
        return pictures.value[id]
    }

    func upload(
        _ file: FileToUpload, from offset: Int64, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        tries.change { $0 += 1 }
        if let error = passing.value.first {
            passing.change { $0.removeFirst() }
            throw error
        }
        if let failure = failures.value[file.name] { throw failure }
        offsets.change { $0.append(offset) }
        var content = (partial.value[file.id] ?? Data()).prefix(Int(offset))
        content += try Data(contentsOf: file.url)
        if let kept = cutOff.value[file.name] {
            cutOff.change { $0[file.name] = nil }
            partial.change { $0[file.id] = content.prefix(kept) }
            if let failure = afterCutOff.value { failures.change { $0[file.name] = failure } }
            throw SanctuaryError.unreachable
        }
        progress(0.5)
        sent.change { $0.append(file) }
        var record = RemoteFile(
            id: damaged.value.contains(file.name) ? UUID() : file.id, name: file.name,
            contentType: file.contentType, sizeBytes: checksum.sizeBytes, sha256: checksum.sha256,
            uploadedAt: Sample.now, takenAt: file.takenAt, takenMonth: "2027-01", groupID: file.groupID,
            hasThumbnail: keepsThumbnails.value ? false : nil, folder: file.folder ?? "2027/01", contentTag: file.contentTag)
        record.key = file.key
        record.info = file.info
        record.editOf = file.editOf
        // As the server does, a newer edit moves the one before to Recently deleted.
        if let original = file.editOf {
            for earlier in stored.value where earlier.file.editOf == original && earlier.file.id != file.id {
                move(earlier.file.id, from: stored, to: bin)
            }
        }
        // As the server does, an ID it already has is not stored a second time.
        stored.change { entries in
            if !entries.contains(where: { $0.file.id == record.id }) { entries.append((record, content)) }
        }
        return record
    }

    func delete(id: UUID, from server: URL, accessToken: String) async throws {
        let held = stored.value.contains { $0.file.id == id && undeletable.value.contains($0.file.name) }
        if held { throw SanctuaryError.unreachable }
        move(id, from: stored, to: bin)
    }

    func listDeleted(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        let files = bin.value.map(\.file).map { file in
            var copy = RemoteFile(
                id: file.id, name: file.name, contentType: file.contentType, sizeBytes: file.sizeBytes,
                sha256: file.sha256, uploadedAt: file.uploadedAt, takenAt: file.takenAt, takenMonth: file.takenMonth,
                groupID: file.groupID, eraseAt: Sample.now, contentTag: file.contentTag)
            copy.editOf = file.editOf
            return copy
        }
        return RemoteFilePage(files: files, next: nil)
    }

    func restore(id: UUID, on server: URL, accessToken: String) async throws {
        move(id, from: bin, to: stored)
    }

    func erase(id: UUID, from server: URL, accessToken: String) async throws {
        bin.change { $0.removeAll { $0.file.id == id } }
    }

    func emptyDeleted(on server: URL, accessToken: String) async throws {
        bin.value = []
    }

    private func move(
        _ id: UUID, from: Shared<[(file: RemoteFile, content: Data)]>,
        to: Shared<[(file: RemoteFile, content: Data)]>
    ) {
        guard let entry = from.value.first(where: { $0.file.id == id }) else { return }
        from.change { $0.removeAll { $0.file.id == id } }
        to.change { $0.append(entry) }
    }

    /// Two to a page, to go through paging.
    func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        let files = stored.value.map { entry in
            var file = entry.file
            if keepsThumbnails.value { file.hasThumbnail = pictures.value[file.id] != nil }
            return file
        }
        let start = after.flatMap { id in files.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0
        let page = Array(files.dropFirst(start).prefix(2))
        return RemoteFilePage(files: page, next: start + page.count < files.count ? page.last?.id : nil)
    }

    func download(
        id: UUID, from server: URL, accessToken: String, to destination: URL, unmeteredOnly: Bool
    ) async throws {
        guard let found = stored.value.first(where: { $0.file.id == id }) else { throw SanctuaryError.fileNotFound }
        try (damaged.value.contains(found.file.name) ? Data("wrong".utf8) : found.content).write(to: destination)
    }
}

final class FakeNetwork: NetworkAccessor {
    let expensive = Shared(false)
    func isExpensive() async -> Bool { expensive.value }
    func updates() -> AsyncStream<Connection> { AsyncStream { $0.finish() } }
}

struct FakeTokens: AccessTokenEngine {
    func access() async throws -> Access { Access(server: Sample.server, accessToken: "access-1") }
    func tokens(from grant: TokenGrant, replacing old: Tokens?) -> Tokens {
        Tokens(accessToken: grant.accessToken, refreshToken: grant.refreshToken, expiresAt: Sample.now)
    }
}

/// The managers with fakes around them, and real files in a folder of their own.
struct PhotoWorld {
    let photos = FakePhotos()
    let server = FakeServer()
    let network = FakeNetwork()
    var vaults: any VaultEngine { encrypts ? FixedVaults(files: files) : PlainVaults(files: files) }
    var encrypts = false
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    var files: DiskLocalFileAccessor { DiskLocalFileAccessor(root: root.appending(path: "files")) }
    var cache: DiskChecksumCacheAccessor { DiskChecksumCacheAccessor(file: root.appending(path: "state/checksums")) }
    var excluded: DiskChecksumCacheAccessor {
        DiskChecksumCacheAccessor(file: root.appending(path: "state/excluded"))
    }
    var refused: DiskChecksumCacheAccessor { DiskChecksumCacheAccessor(file: root.appending(path: "state/refused")) }
    var thumbnails: DiskThumbnailCacheAccessor {
        DiskThumbnailCacheAccessor(folder: root.appending(path: "state/thumbnails"))
    }
    let rule = FakeRule()
    var library: DefaultLibraryEngine {
        DefaultLibraryEngine(
            accessTokens: FakeTokens(), accounts: TestLibrary.account(), remoteFiles: server,
            store: TestLibrary.store(root.appending(path: "state/library")), vaults: vaults)
    }
    /// The waits asked for, none of which is really waited.
    let slept = Shared<[Duration]>([])
    var retries: DefaultRetryEngine { DefaultRetryEngine { [slept] wait in slept.change { $0.append(wait) } } }
    var device: DefaultPhotoDeviceManager {
        DefaultPhotoDeviceManager(
            accessTokens: FakeTokens(), checksums: checksums, remoteFiles: server, localFiles: files,
            photos: photos, cache: cache, thumbnails: thumbnails, rule: rule, vaults: vaults, library: library)
    }
    let documents = FakeDocuments()
    var sharer: DefaultThumbnailEngine {
        DefaultThumbnailEngine(
            cache: thumbnails, photos: photos, remoteFiles: server, makeSha256: { TestSha256() }, vaults: vaults,
            documents: documents)
    }
    var checksums: DefaultChecksumEngine { DefaultChecksumEngine(files: files, makeSha256: { TestSha256() }) }

    var uploadIds: DiskUploadIdAccessor { DiskUploadIdAccessor(file: root.appending(path: "state/uploads")) }

    var backup: DefaultPhotoBackupManager {
        DefaultPhotoBackupManager(
            accessTokens: FakeTokens(), checksums: checksums, remoteFiles: server, localFiles: files,
            photos: photos, cache: cache, excluded: excluded, refused: refused, thumbnails: thumbnails, network: network,
            retries: retries, uploader: DefaultUploadEngine(remoteFiles: server, localFiles: files),
            uploadIds: uploadIds, sharer: sharer, vaults: vaults, library: library)
    }

    /// What "+" goes through.
    var picking: DefaultBackupManager {
        DefaultBackupManager(
            accessTokens: FakeTokens(), checksums: checksums, remoteFiles: server, localFiles: files,
            uploader: DefaultUploadEngine(remoteFiles: server, localFiles: files), rule: rule,
            photos: photos, uploadIds: uploadIds, thumbnails: sharer, cache: cache, vaults: vaults,
            library: library)
    }

    var restores: DefaultPhotoRestoreManager {
        DefaultPhotoRestoreManager(
            accessTokens: FakeTokens(), checksums: checksums, remoteFiles: server, localFiles: files,
            photos: photos, cache: cache, retries: retries, rule: rule, vaults: vaults)
    }

    /// Runs a backup and returns how it ended with the last status.
    func run(_ settings: BackupSettings = BackupSettings(isOn: true), retryRefused: Bool = false) async throws
        -> (BackupOutcome, BackupStatus)
    {
        let status = Shared(BackupStatus())
        let outcome = try await backup.run(settings, retryRefused: retryRefused) { event in
            status.change { $0.apply(event) }
        }
        return (outcome, status.value)
    }

    var temporaryFiles: [String] {
        (try? FileManager.default.subpathsOfDirectory(atPath: root.appending(path: "files").path)) ?? []
    }
}

extension FakePhotos {
    /// Edits an item: each original gets an edited version beside it.
    func edit(_ id: String, _ version: String = "first") {
        let edited: [PhotoResource.Kind: PhotoResource.Kind] = [
            .photo: .editedPhoto, .video: .editedVideo, .pairedVideo: .editedPairedVideo,
        ]
        var item = library.value.first { $0.id == id }!
        let originals = item.resources.filter { $0.kind.original == nil }
        let edits = originals.map { resource in
            let kind = edited[resource.kind]!
            contents.change { $0["\(id) \(kind.rawValue)"] = Data("\(id) \(kind) \(version)".utf8) }
            return PhotoResource(kind: kind, name: "\(version) \(resource.name)", contentType: resource.contentType)
        }
        let changedAt = Date(timeIntervalSince1970: Double(exports.value + version.count + 1000))
        item = PhotoItem(
            id: id, takenAt: item.takenAt, changedAt: changedAt, resources: originals + edits)
        library.change { library in library[library.firstIndex { $0.id == id }!] = item }
    }
}

struct EditedPhotoTests {
    private func items(_ world: PhotoWorld) async throws -> [BackedUpItem] {
        let vault = try world.vaults.current()
        return BackedUpItem.grouping(world.server.stored.value.map(\.file).map(vault.reveal))
    }

    @Test(arguments: [false, true])
    func run_EditedLivePhoto_SendsBothAsOneItem(encrypts: Bool) async throws {
        var world = PhotoWorld()
        world.encrypts = encrypts
        world.photos.take("a", at: 1, live: true)
        world.photos.edit("a")

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1)
        let found = try await items(world)
        #expect(found.count == 1 && found[0].files.count == 4 && found[0].originals.count == 2)
        for original in found[0].originals {
            #expect(found[0].edit(of: original)?.editOf == original.id)
        }
    }

    @Test func run_EditedAfterBackup_SendsOnlyTheEdit() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        _ = try await world.run()
        world.photos.edit("a")

        _ = try await world.run()

        #expect(world.server.sent.value.map(\.name) == ["a.heic", "first a.heic"])
        #expect(world.server.sent.value[1].editOf == world.server.sent.value[0].id)
    }

    @Test func run_BackToAnEarlierEdit_SendsItAgainUnderANewId() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        for version in ["first", "second", "first"] {
            world.photos.edit("a", version)
            _ = try await world.run()
        }

        let sent = world.server.sent.value
        #expect(sent.map(\.name) == ["a.heic", "first a.heic", "second a.heic", "first a.heic"])
        #expect(sent[3].id != sent[1].id)
        let found = try await items(world)
        #expect(found[0].edit(of: found[0].originals[0])?.id == sent[3].id)
    }

    @Test func run_OriginalDeletedFromTheServer_DoesNotSendALaterEdit() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        _ = try await world.run()
        try await world.backup.remove(try await items(world)[0])
        world.photos.edit("a")

        _ = try await world.run()

        #expect(world.server.stored.value.isEmpty && world.server.sent.value.count == 1)
    }

    @Test(arguments: [false, true])
    func restore_EditedItems_PutsBackOriginalAndEditAsOne(encrypts: Bool) async throws {
        var world = PhotoWorld()
        world.encrypts = encrypts
        world.photos.take("live", at: 2, live: true)
        world.photos.take("clip", at: 1, video: true)
        world.photos.edit("live")
        world.photos.edit("clip")
        _ = try await world.run()
        world.photos.library.value = []
        let found = try await items(world)

        let result = try await world.restores.restore(found) { _ in }
        let again = try await world.restores.restore(found) { _ in }

        #expect(result == RestoreResult(restored: 2) && again == RestoreResult(alreadyOnDevice: 2))
        #expect(
            world.photos.added.value.map(\.kinds) == [
                [.photo, .pairedVideo, .editedPhoto, .editedPairedVideo], [.video, .editedVideo],
            ])
    }

    @Test func presence_EditUndoneOnTheDevice_StillCountsAsThere() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.photos.edit("a")
        _ = try await world.run()
        world.photos.library.value = []
        world.photos.take("a", at: 1)
        _ = try await world.run()

        let found = try await items(world)
        let presence = try await world.device.presence(of: found)
        let result = try await world.restores.restore(found) { _ in }

        #expect(presence.onDevice.values.sorted() == ["a"])
        #expect(result == RestoreResult(alreadyOnDevice: 1))
    }

    @Test func planRemoval_EditBackedUpOrNot_IsRemovedOnlyWhenItIs() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 2)
        world.photos.take("b", at: 1)
        world.photos.edit("a")
        _ = try await world.run()
        world.photos.edit("b")

        let plan = try await world.device.planRemoval(of: try await items(world))

        #expect(plan.candidates.map(\.id) == ["a"])
    }

    @Test func thumbnail_EditedItem_IsOfTheEditedVersion() async throws {
        let world = PhotoWorld()
        world.server.keepsThumbnails.value = true
        world.photos.take("a", at: 1)
        _ = try await world.run()
        world.photos.edit("a")
        _ = try await world.run()

        let found = try await items(world)

        #expect(await world.device.thumbnail(of: found[0], onDeviceAs: "a") == Data("picture a".utf8))
    }
}

struct PhotoBackupTests {
    @Test func run_NewLibrary_SendsEverythingNewestFirstAndLeavesNoCopies() async throws {
        let world = PhotoWorld()
        world.photos.take("old", at: 100)
        world.photos.take("new", at: 200, live: true)

        let (outcome, status) = try await world.run()

        #expect(outcome == .finished)
        #expect(status.total == 2 && status.backedUp == 2 && status.failed == 0)
        let sent = world.server.sent.value
        #expect(sent.map(\.name) == ["new.heic", "new.mov", "old.heic"])
        #expect(sent[0].groupID != nil && sent[0].groupID == sent[1].groupID && sent[2].groupID == nil)
        #expect(sent[0].takenAt == Date(timeIntervalSince1970: 200))
        #expect(sent.map(\.unmeteredOnly) == [true, true, true])
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func run_Again_ReadsAndSendsNothing() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1, live: true)
        world.photos.take("b", at: 2)
        world.photos.take("c", at: 3)
        _ = try await world.run()
        world.photos.exports.value = 0

        let (_, status) = try await world.run()

        #expect(status.backedUp == 3)
        #expect(world.photos.exports.value == 0 && world.server.sent.value.count == 4)
    }

    @Test func run_AfterReinstall_SendsNothingTheServerHas() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1, live: true)
        _ = try await world.run()
        try FileManager.default.removeItem(at: world.root.appending(path: "state"))

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1)
        #expect(world.server.sent.value.count == 2)
    }

    @Test func run_LivePhotoHalfSent_SendsTheRestIntoTheSameGroup() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1, live: true)
        world.server.failures.value = ["a.mov": .unreachable]
        await #expect(throws: SanctuaryError.unreachable) { try await world.run() }
        world.server.failures.value = [:]

        _ = try await world.run()

        let sent = world.server.sent.value
        #expect(sent.map(\.name) == ["a.heic", "a.mov"])
        #expect(sent[0].groupID == sent[1].groupID)
    }

    @Test(arguments: [SanctuaryError.fileTooLarge(limitBytes: 1), .uploadDamaged])
    func run_OneItemRefused_CarriesOnWithTheRest(error: SanctuaryError) async throws {
        let world = PhotoWorld()
        world.photos.take("big", at: 2)
        world.photos.take("small", at: 1)
        world.server.failures.value = ["big.heic": error]

        let (outcome, status) = try await world.run()

        #expect(outcome == .finished)
        #expect(status.backedUp == 1 && status.failed == 1 && status.lastFailure == error)
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func run_ServerRecordDiffers_CountsItAsFailed() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.server.damaged.value = ["a.heic"]

        let (_, status) = try await world.run()

        #expect(status.failed == 1 && status.lastFailure == .uploadDamaged)
    }

    @Test func run_OriginalUnavailable_CarriesOn() async throws {
        let world = PhotoWorld()
        world.photos.take("cloud", at: 2)
        world.photos.take("here", at: 1)
        world.photos.unavailable.value = ["cloud"]

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1 && status.failed == 1)
    }

    @Test func run_StorageLimitReached_Stops() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 2)
        world.photos.take("b", at: 1)
        world.server.failures.value = ["a.heic": .userLimitReached(limitBytes: 5)]

        await #expect(throws: SanctuaryError.userLimitReached(limitBytes: 5)) { try await world.run() }

        #expect(world.server.sent.value.isEmpty && world.temporaryFiles.isEmpty)
    }

    @Test(arguments: [true, false])
    func run_OnMobileData_WaitsOnlyWhenAskedTo(wifiOnly: Bool) async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.network.expensive.value = true

        let (outcome, _) = try await world.run(BackupSettings(isOn: true, wifiOnly: wifiOnly))

        #expect(outcome == (wifiOnly ? .waitingForWiFi : .finished))
        #expect(world.server.sent.value.count == (wifiOnly ? 0 : 1))
    }

    @Test func run_WithoutVideos_LeavesThemOut() async throws {
        let world = PhotoWorld()
        world.photos.take("clip", at: 2, video: true)
        world.photos.take("a", at: 1)

        let (_, status) = try await world.run(BackupSettings(isOn: true, includesVideos: false))

        #expect(status.total == 1)
        #expect(world.server.sent.value.map(\.name) == ["a.heic"])
    }

    @Test func remove_LivePhotoStoppedHalfWay_CanBeFinishedAndNeitherHalfIsSentAgain() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1, live: true)
        _ = try await world.run()
        world.server.undeletable.value = ["a.mov"]
        let item = BackedUpItem.grouping(world.server.stored.value.map(\.file))[0]

        await #expect(throws: SanctuaryError.unreachable) { try await world.backup.remove(item) }
        _ = try await world.run()
        #expect(world.server.sent.value.count == 2)

        world.server.undeletable.value = []
        try await world.backup.remove(item)
        _ = try await world.run()

        #expect(world.server.stored.value.isEmpty && world.server.sent.value.count == 2)
    }

    @Test func recover_DeletedItem_IsBackedUpAgainWithoutBeingSent() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1, live: true)
        _ = try await world.run()
        try await world.backup.remove(BackedUpItem.grouping(world.server.stored.value.map(\.file))[0])
        let deleted = try await world.backup.deleted()
        #expect(deleted.count == 1 && deleted[0].files.count == 2)

        try await world.backup.recover(deleted[0])
        let (_, status) = try await world.run()

        #expect(status.total == 1 && status.backedUp == 1)
        #expect(world.server.stored.value.count == 2 && world.server.sent.value.count == 2)
    }

    @Test func run_AfterReinstall_DoesNotSendWhatIsRecentlyDeleted() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        _ = try await world.run()
        try await world.backup.remove(BackedUpItem.grouping(world.server.stored.value.map(\.file))[0])
        try FileManager.default.removeItem(at: world.root.appending(path: "state"))

        _ = try await world.run()

        #expect(world.server.stored.value.isEmpty && world.server.sent.value.count == 1)
    }

    @Test(arguments: [true, false])
    func erase_DeletedItem_IsGoneAndStillNotSentAgain(everything: Bool) async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        _ = try await world.run()
        try await world.backup.remove(BackedUpItem.grouping(world.server.stored.value.map(\.file))[0])

        if everything {
            try await world.backup.emptyDeleted()
        } else {
            try await world.backup.erase(try await world.backup.deleted()[0])
        }
        _ = try await world.run()

        #expect(try await world.backup.deleted().isEmpty)
        #expect(world.server.sent.value.count == 1)
    }

    @Test func remove_ItemStillOnTheDevice_IsNeverSentAgain() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 2, live: true)
        world.photos.take("b", at: 1)
        _ = try await world.run()
        let items = BackedUpItem.grouping(world.server.stored.value.map(\.file))

        try await world.backup.remove(items[0])
        let (_, status) = try await world.run()
        // Read again, as after an edit of the item's details.
        try FileManager.default.removeItem(at: world.root.appending(path: "state/checksums"))
        _ = try await world.run()

        #expect(status.total == 1 && status.backedUp == 1)
        #expect(world.server.stored.value.map(\.file.name) == ["b.heic"])
        #expect(world.server.sent.value.count == 3)
    }

    @Test(arguments: [PhotoAccess.denied, .notAsked])
    func run_WithoutAccess_Fails(access: PhotoAccess) async {
        let world = PhotoWorld()
        world.photos.granted.value = access

        await #expect(throws: SanctuaryError.photoAccessDenied) { try await world.run() }
    }

    @Test func cache_LineCutShort_IsSkippedAndLaterOnesAreKept() throws {
        let world = PhotoWorld()
        let checksum = FileChecksum(sizeBytes: 1, sha256: Data([1]))
        try world.cache.save(checksum, for: "a")
        let file = world.root.appending(path: "state/checksums")
        try (Data(contentsOf: file) + Data("\n{\"key\":".utf8)).write(to: file)

        try world.cache.save(checksum, for: "b")

        #expect(try world.cache.load() == ["a": checksum, "b": checksum])
    }

    @Test func settings_Saved_AreLoadedAgain() {
        let settings = UserDefaultsBackupSettingsAccessor(suite: "test-\(UUID())")
        #expect(settings.load() == BackupSettings())

        settings.save(BackupSettings(isOn: true, wifiOnly: false, includesVideos: false))

        #expect(settings.load() == BackupSettings(isOn: true, wifiOnly: false, includesVideos: false))
    }
}

struct PhotoRestoreTests {
    /// Backs up, then empties the library, as on a new phone.
    private func backedUp() async throws -> (PhotoWorld, [BackedUpItem]) {
        let world = PhotoWorld()
        world.photos.take("live", at: 200, live: true)
        world.photos.take("clip", at: 100, video: true)
        _ = try await world.run()
        world.photos.library.value = []
        return (world, BackedUpItem.grouping(world.server.stored.value.map(\.file)))
    }

    @Test func restore_NewPhone_PutsBackEachItemWithItsDate() async throws {
        let (world, items) = try await backedUp()
        let done = Shared(0)

        let result = try await world.restores.restore(items) { done.value = $0 }

        #expect(result == RestoreResult(restored: 2))
        #expect(done.value == 2)
        let added = world.photos.added.value
        #expect(added.map(\.names) == [["live.heic", "live.mov"], ["clip.mov"]])
        #expect(added.map(\.kinds) == [[.photo, .pairedVideo], [.video]])
        #expect(added[0].takenAt == Date(timeIntervalSince1970: 200))
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func restore_StillOnTheDevice_IsNotAddedTwice() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        _ = try await world.run()

        let result = try await world.restores.restore(
            BackedUpItem.grouping(world.server.stored.value.map(\.file))) { _ in }

        #expect(result == RestoreResult(alreadyOnDevice: 1))
        #expect(world.photos.added.value.isEmpty)
    }

    @Test func restore_Again_IsKnownToBeThereWithoutABackupReadingItFirst() async throws {
        let (world, items) = try await backedUp()
        _ = try await world.restores.restore(items) { _ in }

        let presence = try await world.device.presence(of: items)
        let result = try await world.restores.restore(items) { _ in }

        #expect(Set(presence.onDevice.keys) == Set(items.map(\.id)))
        #expect(result == RestoreResult(alreadyOnDevice: 2))
        #expect(world.photos.added.value.count == 2)
    }

    @Test(arguments: [true, false])
    func restore_OneItemFails_CarriesOnAndAddsNothingOfIt(damaged: Bool) async throws {
        let (world, items) = try await backedUp()
        if damaged {
            world.server.damaged.value = ["live.mov"]
        } else {
            world.photos.unavailable.value = ["live.heic"]
        }

        let result = try await world.restores.restore(items) { _ in }

        #expect(result == RestoreResult(restored: 1, failed: 1))
        #expect(world.photos.added.value.map(\.names) == [["clip.mov"]])
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func restore_WithoutAccess_Fails() async {
        let world = PhotoWorld()
        world.photos.granted.value = .denied

        await #expect(throws: SanctuaryError.photoAccessDenied) { try await world.restores.restore([]) { _ in } }
    }
}

struct RetryTests {
    @Test func upload_TemporaryProblem_IsTriedAgainWithTheSameID() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.server.passing.value = [.unreachable, .serverFailed(status: 503)]
        let waits = Shared<[Int]>([])

        let outcome = try await world.backup.run(BackupSettings(isOn: true), retryRefused: false) {
            if case .waiting(let seconds) = $0 { waits.change { $0.append(seconds) } }
        }

        #expect(outcome == .finished)
        #expect(waits.value == [2, 8] && world.slept.value == [.seconds(2), .seconds(8)])
        #expect(world.server.tries.value == 3 && world.server.stored.value.count == 1)
    }

    @Test func upload_NeverAnswered_StopsAfterFourTries() async {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.server.failures.value = ["a.heic": .unreachable]

        await #expect(throws: SanctuaryError.unreachable) { try await world.run() }

        #expect(world.server.tries.value == 4 && world.slept.value.count == 3)
    }

    @Test(arguments: [
        SanctuaryError.fileTooLarge(limitBytes: 1), .userLimitReached(limitBytes: 1), .serverStorageFull,
        .signInExpired, .serverFailed(status: 400),
    ])
    func upload_PermanentProblem_IsNotTriedAgain(error: SanctuaryError) async {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.server.failures.value = ["a.heic": error]

        _ = try? await world.run()

        #expect(world.server.tries.value == 1 && world.slept.value.isEmpty)
    }

    @Test func run_TooLarge_IsLeftAloneUntilAskedFor() async throws {
        let world = PhotoWorld()
        world.photos.take("big", at: 1)
        world.server.failures.value = ["big.heic": .fileTooLarge(limitBytes: 1)]
        _ = try await world.run()

        let (_, again) = try await world.run()
        #expect(again.failed == 1 && world.server.tries.value == 1)
        #expect(again.entries[0].state == .failed(.fileTooLarge(limitBytes: nil)))

        world.server.failures.value = [:]
        let (_, retried) = try await world.run(retryRefused: true)
        #expect(retried.backedUp == 1 && retried.failed == 0)
        let (_, after) = try await world.run()
        #expect(after.backedUp == 1 && after.failed == 0)
    }

    @Test func run_ServerFailsOnOneItem_CarriesOnWithTheRest() async throws {
        let world = PhotoWorld()
        world.photos.take("bad", at: 2)
        world.photos.take("good", at: 1)
        world.server.failures.value = ["bad.heic": .serverFailed(status: 500)]

        let (outcome, status) = try await world.run()

        #expect(outcome == .finished && status.backedUp == 1 && status.failed == 1)
    }

    @Test func run_ServerFailsThreeInARow_Stops() async {
        let world = PhotoWorld()
        for (index, name) in ["a", "b", "c", "d"].enumerated() {
            world.photos.take(name, at: Double(10 - index))
            world.server.failures.value["\(name).heic"] = .serverFailed(status: 500)
        }

        await #expect(throws: SanctuaryError.serverFailed(status: 500)) { try await world.run() }

        #expect(world.server.tries.value == 12)
    }

    @Test func status_Events_KeepTheCountsInStep() {
        var status = BackupStatus()
        let entry = { BackupEntry(id: $0, name: $0, isVideo: false, takenAt: nil, state: .waiting) }
        status.apply(.planned([entry("a"), entry("b"), entry("c")]))
        status.apply(.changed(id: "a", .uploading))
        status.apply(.progress(0.5))
        #expect(status.sending == "a" && status.fraction == 0.5 && status.count(.uploading) == 1)

        status.apply(.changed(id: "a", .backedUp))
        status.apply(.changed(id: "b", .failed(.uploadDamaged)))
        status.apply(.changed(id: "c", .uploading))
        status.apply(.waiting(seconds: 8))
        status.apply(.changed(id: "unknown", .backedUp))
        #expect(status.retryingIn == 8)
        status.stopped()

        #expect(BackupCategory.allCases.map(status.count) == [1, 1, 0, 1])
        #expect(status.lastFailure == .uploadDamaged && status.sending == nil && status.retryingIn == nil)
        #expect(BackupCategory.failed.includes(status.entries[1].state))
    }
}

struct UndoneEditTests {
    /// A photo and a Live Photo, both edited after the originals were backed up, then backed up again.
    private func edited(encrypts: Bool = false) async throws -> PhotoWorld {
        var world = PhotoWorld()
        world.encrypts = encrypts
        world.photos.take("a", at: 2)
        world.photos.take("live", at: 1, live: true)
        world.photos.edit("a")
        world.photos.edit("live")
        _ = try await world.run()
        return world
    }

    private func edits(_ world: PhotoWorld) -> [String] {
        let vault = try! world.vaults.current()
        return world.server.stored.value.map(\.file).map(vault.reveal).filter { $0.editOf != nil }.map(\.name).sorted()
    }

    @Test(arguments: [false, true])
    func run_EditUndone_MovesTheEditedVersionsToRecentlyDeleted(encrypts: Bool) async throws {
        let world = try await edited(encrypts: encrypts)
        #expect(edits(world).count == 3)
        world.photos.revert("live")

        let (_, status) = try await world.run()

        #expect(edits(world) == ["first a.heic"] && status.backedUp == 2)
        _ = try await world.run()
        #expect(edits(world) == ["first a.heic"])
    }

    @Test func run_EditUndoneThenMadeAgain_SendsItAgain() async throws {
        let world = try await edited()
        world.photos.revert("a")
        _ = try await world.run()
        world.photos.edit("a")

        _ = try await world.run()

        #expect(edits(world).count == 3)
    }

    @Test func run_ItemGoneNotSelectedOrStillAdjusted_KeepsTheEdit() async throws {
        let world = try await edited()
        let library = world.photos.library.value
        // Not allowed under Limited Access, or removed: either way it is not in the list.
        world.photos.library.value = []
        _ = try await world.run()
        #expect(edits(world).count == 3)

        // Shown edited although the edited version cannot be had.
        world.photos.library.value = library.map { item in
            PhotoItem(
                id: item.id, takenAt: item.takenAt, changedAt: Date(timeIntervalSince1970: 5),
                resources: item.resources.filter { $0.kind.original == nil }, hasAdjustments: true)
        }
        _ = try await world.run()

        #expect(edits(world).count == 3)
    }

    @Test func run_EditMadeElsewhere_IsKept() async throws {
        let world = try await edited()
        // The same photo on a device that never had the edit.
        let other = PhotoWorld()
        other.photos.take("a", at: 2)
        other.server.stored.value = world.server.stored.value

        _ = try await other.run()

        #expect(other.server.stored.value.filter { $0.file.editOf != nil }.count == 3)
    }

    @Test func run_ACopyStillHoldsTheEdit_IsKept() async throws {
        let world = try await edited()
        let copy = world.photos.library.value.first { $0.id == "a" }!
        for resource in copy.resources {
            world.photos.contents.change {
                $0["copy \(resource.kind.rawValue)"] = $0["a \(resource.kind.rawValue)"]
            }
        }
        world.photos.library.change {
            $0.append(
                PhotoItem(id: "copy", takenAt: copy.takenAt, changedAt: copy.changedAt, resources: copy.resources))
        }
        _ = try await world.run()
        world.photos.revert("a")

        _ = try await world.run()

        #expect(edits(world).count == 3)
    }

    @Test func run_RestoredThenReverted_MovesTheEditedVersion() async throws {
        let world = try await edited()
        let vault = try world.vaults.current()
        let items = BackedUpItem.grouping(world.server.stored.value.map(\.file).map(vault.reveal))
        world.photos.library.value = []
        _ = try await world.restores.restore(items) { _ in }
        let restored = world.photos.library.value.first { $0.resources.count == 2 && !$0.isVideo }!
        world.photos.revert(restored.id)

        _ = try await world.run()

        #expect(edits(world).count == 2)
    }

    @Test func run_EditUndone_ReplacesTheOriginalsPicture() async throws {
        let world = PhotoWorld()
        world.server.keepsThumbnails.value = true
        world.photos.take("a", at: 1)
        world.photos.edit("a")
        _ = try await world.run()
        let original = world.server.stored.value.first { $0.file.editOf == nil }!.file
        // Never drawn from an edited item.
        #expect(world.server.pictures.value[original.id] == nil)
        world.photos.revert("a")

        _ = try await world.run()

        #expect(world.server.pictures.value[original.id] != nil)
        #expect(world.thumbnails.load(FileChecksum(sizeBytes: original.sizeBytes, sha256: original.sha256)) != nil)
    }

    @Test func run_WiFiOnlyOnMobileData_WaitsWithoutAskingTheServer() async throws {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        world.network.expensive.value = true
        world.server.passing.value = [.unreachable]

        let (outcome, _) = try await world.run(BackupSettings(isOn: true, wifiOnly: true))

        #expect(outcome == .waitingForWiFi && world.server.passing.value.count == 1)
    }
}

struct PhotoDeviceTests {
    /// Two photos and a Live Photo, all backed up.
    private func backedUp() async throws -> (PhotoWorld, [BackedUpItem]) {
        let world = PhotoWorld()
        world.photos.take("live", at: 3, live: true)
        world.photos.take("a", at: 2)
        world.photos.take("b", at: 1)
        _ = try await world.run()
        return (world, BackedUpItem.grouping(world.server.stored.value.map(\.file)))
    }

    private func change(_ world: PhotoWorld, _ id: String, edited: Bool) {
        world.photos.library.change { library in
            let at = library.firstIndex { $0.id == id }!
            let old = library[at]
            library[at] = PhotoItem(
                id: old.id, takenAt: old.takenAt, changedAt: Date(timeIntervalSince1970: 999),
                resources: old.resources, hasUnsavedParts: edited)
        }
    }

    @Test func presence_AfterBackup_FindsEachItemAndCountsTheUnread() async throws {
        let (world, items) = try await backedUp()
        world.photos.take("new", at: 4)
        world.photos.library.change { $0.removeAll { $0.id == "b" } }

        let presence = try await world.device.presence(of: items)

        #expect(presence.onDevice.values.sorted() == ["a", "live"])
        #expect(presence.unchecked == 1)
    }

    @Test func presence_WithoutAccess_IsEmpty() async throws {
        let (world, items) = try await backedUp()
        world.photos.granted.value = .denied

        #expect(try await world.device.presence(of: items) == DevicePresence(isKnown: false))
    }

    @Test func remove_BackedUp_RemovesAllOfItAndKeepsAPicture() async throws {
        let (world, items) = try await backedUp()

        let plan = try await world.device.planRemoval(of: items)
        #expect(plan.candidates.count == 3 && world.photos.removed.value.isEmpty)
        let count = try await world.device.remove(plan)

        #expect(count == 3 && world.photos.library.value.isEmpty)
        #expect(await world.device.thumbnail(of: items[0], onDeviceAs: nil) == Data("picture live".utf8))
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func planRemoval_OnlyTheAskedItems() async throws {
        let (world, items) = try await backedUp()

        let plan = try await world.device.planRemoval(of: [items[1]])

        #expect(plan.candidates.map(\.id) == ["a"])
    }

    @Test func planRemoval_EditedOrUnreadable_IsKept() async throws {
        let (world, items) = try await backedUp()
        change(world, "a", edited: true)
        // Changed, so read again under a new key, and the old one no longer matches it.
        #expect(try await world.device.planRemoval(of: items).candidates.map(\.id) == ["live", "b"])
        world.photos.library.change { $0.removeAll { $0.id == "a" } }
        world.photos.take("raw", at: 2)
        _ = try await world.run()
        world.photos.library.change { library in
            let at = library.firstIndex { $0.id == "raw" }!
            let old = library[at]
            library[at] = PhotoItem(
                id: old.id, takenAt: old.takenAt, changedAt: old.changedAt, resources: old.resources,
                hasUnsavedParts: true)
        }
        world.photos.unavailable.value = ["b"]

        let plan = try await world.device.planRemoval(
            of: BackedUpItem.grouping(world.server.stored.value.map(\.file)))

        #expect(plan.edited == 1 && plan.unreadable == 1)
        #expect(plan.candidates.map(\.id) == ["live"])
    }

    @Test(arguments: [true, false])
    func planRemoval_NotCompletelyOnTheServer_IsKept(binned: Bool) async throws {
        let (world, items) = try await backedUp()
        let video = world.server.stored.value.first { $0.file.name == "live.mov" }!.file
        // The second half of the Live Photo is in Recently deleted, or gone altogether.
        try await world.server.delete(id: video.id, from: Sample.server, accessToken: "")
        if !binned {
            try await world.server.erase(id: video.id, from: Sample.server, accessToken: "")
        }

        let plan = try await world.device.planRemoval(of: [items[0]])

        #expect(plan.candidates.isEmpty && plan.notBackedUp == 1)
    }

    @Test func remove_DeletedFromTheServerMeanwhile_IsKept() async throws {
        let (world, items) = try await backedUp()
        let plan = try await world.device.planRemoval(of: items)
        let a = world.server.stored.value.first { $0.file.name == "a.heic" }!.file
        try await world.server.delete(id: a.id, from: Sample.server, accessToken: "")
        change(world, "b", edited: false)

        let count = try await world.device.remove(plan)

        #expect(count == 1 && world.photos.removed.value == ["live"])
    }

    @Test func remove_NothingStillHolds_DoesNotAskTheSystem() async throws {
        let (world, items) = try await backedUp()
        let plan = try await world.device.planRemoval(of: items)
        world.server.stored.value = []
        world.photos.removeRefused.value = true

        #expect(try await world.device.remove(plan) == 0)
    }

    @Test func remove_UserSaysNo_RemovesNothing() async throws {
        let (world, items) = try await backedUp()
        let plan = try await world.device.planRemoval(of: items)
        world.photos.removeRefused.value = true

        await #expect(throws: CancellationError.self) { try await world.device.remove(plan) }

        #expect(world.photos.library.value.count == 3)
    }

    @Test func planRemoval_WithoutAccess_Fails() async {
        let world = PhotoWorld()
        world.photos.granted.value = .denied

        await #expect(throws: SanctuaryError.photoAccessDenied) { try await world.device.planRemoval(of: []) }
    }

    @Test func thumbnail_NoneKeptAndNotOnDevice_IsNil() async throws {
        let world = PhotoWorld()
        world.photos.pictureless.value = ["a"]
        world.photos.take("a", at: 1)
        _ = try await world.run()
        let item = BackedUpItem.grouping(world.server.stored.value.map(\.file))[0]

        #expect(await world.device.thumbnail(of: item, onDeviceAs: nil) == nil)
        #expect(await world.device.thumbnail(of: item, onDeviceAs: "a") == nil)
        world.photos.pictureless.value = []
        #expect(await world.device.thumbnail(of: item, onDeviceAs: "a") != nil)
        #expect(await world.device.thumbnail(of: item, onDeviceAs: nil) != nil)
    }
}

struct ResumeTests {
    private func world() -> PhotoWorld {
        let world = PhotoWorld()
        world.photos.take("a", at: 1)
        return world
    }

    private var whole: Data { Data("a photo".utf8) }

    @Test func run_CutOff_ContinuesWhereItStopped() async throws {
        let world = world()
        world.server.cutOff.value = ["a.heic": 3]

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1)
        #expect(world.server.offsets.value == [0, 3])
        #expect(world.server.stored.value.map(\.content) == [whole])
        #expect(world.temporaryFiles.isEmpty)
    }

    @Test func run_AfterTheAppWasClosed_ContinuesUnderTheSameID() async throws {
        let world = world()
        // Cut off, and then the server cannot be reached for the rest of the run.
        world.server.cutOff.value = ["a.heic": 3]
        world.server.afterCutOff.value = .serverStorageFull
        await #expect(throws: SanctuaryError.serverStorageFull) { _ = try await world.run() }
        world.server.failures.value = [:]

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1)
        #expect(world.server.offsets.value == [0, 3])
        #expect(world.server.stored.value.map(\.file.id) == Array(world.server.partial.value.keys))
        #expect(world.server.stored.value.map(\.content) == [whole])
    }

    @Test func run_ContentRefused_TriesAgainUnderAnotherID() async throws {
        let world = world()
        world.server.passing.value = [.uploadDamaged]

        let (_, status) = try await world.run()

        #expect(status.backedUp == 1)
        #expect(try world.uploadIds.load().values.map { $0 } == world.server.stored.value.map(\.file.id))
    }

    private func part(of content: String = "hello") throws -> (PhotoWorld, FileToUpload, FileChecksum) {
        let world = PhotoWorld()
        let url = try world.files.newFile()
        try Data(content.utf8).write(to: url)
        let file = FileToUpload(url: url, name: "a.txt", contentType: "text/plain")
        return (world, file, FileChecksum(sizeBytes: Int64(content.utf8.count), sha256: Data([1])))
    }

    private func upload(_ world: PhotoWorld, _ file: FileToUpload, _ checksum: FileChecksum) async throws
        -> [Double]
    {
        let progress = Shared<[Double]>([])
        let engine = DefaultUploadEngine(remoteFiles: world.server, localFiles: world.files)
        _ = try await engine.upload(
            file, checksum: checksum, to: FakeTokens().access(), resuming: true
        ) { sent in progress.change { $0.append(sent) } }
        return progress.value
    }

    @Test func upload_Continued_ReportsProgressThroughTheWholeFile() async throws {
        let (world, file, checksum) = try part()
        world.server.partial.value = [file.id: Data("he".utf8)]

        let progress = try await upload(world, file, checksum)

        #expect(progress == [0.7])
        #expect(world.server.stored.value.map(\.content) == [Data("hello".utf8)])
    }

    @Test func upload_ServerNowHasAnotherAmount_UsesWhatItSays() async throws {
        let (world, file, checksum) = try part()
        world.server.partial.value = [file.id: Data("hel".utf8)]
        world.server.passing.value = [.uploadOffsetMismatch(offset: 2)]

        _ = try await upload(world, file, checksum)

        #expect(world.server.offsets.value == [2])
        #expect(world.server.stored.value.map(\.content) == [Data("hello".utf8)])
    }

    @Test func upload_ServerHasMoreThanTheFile_SendsItAll() async throws {
        let (world, file, checksum) = try part()
        world.server.partial.value = [file.id: Data("hello, more".utf8)]

        _ = try await upload(world, file, checksum)

        #expect(world.server.offsets.value == [0])
    }

    @Test func upload_TheRestCannotBeCopied_SendsItAll() async throws {
        let (world, file, checksum) = try part()
        world.server.partial.value = [file.id: Data("he".utf8)]
        let engine = DefaultUploadEngine(remoteFiles: world.server, localFiles: FullDisk(files: world.files))

        _ = try await engine.upload(file, checksum: checksum, to: FakeTokens().access(), resuming: true) { _ in }

        #expect(world.server.offsets.value == [0])
        #expect(world.temporaryFiles.filter { $0.hasSuffix("content") }.count == 1)
    }

    @Test func uploadIds_LastSavedCounts_AndSurvivesALineCutShort() throws {
        let world = PhotoWorld()
        let checksum = FileChecksum(sizeBytes: 1, sha256: Data([1]))
        let last = UUID()
        try world.uploadIds.save(UUID(), for: checksum)
        let file = world.root.appending(path: "state/uploads")
        try Data((try String(contentsOf: file, encoding: .utf8) + "\n{\"che").utf8).write(to: file)
        try world.uploadIds.save(last, for: checksum)

        #expect(try world.uploadIds.load() == [checksum: last])
    }

    @Test func uploadIds_FileCannotBeUsed_SaysSo() throws {
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let ids = DiskUploadIdAccessor(file: folder.url)

        #expect(throws: SanctuaryError.deviceStorage) { _ = try ids.load() }
    }
}

/// A device with no room for another copy.
private struct FullDisk: LocalFileAccessor {
    let files: DiskLocalFileAccessor

    func read(_ url: URL, consume: (Data) throws -> Void) throws { try files.read(url, consume: consume) }
    func copy(_ url: URL, from offset: Int64, to destination: URL) throws { throw SanctuaryError.deviceStorage }
    func write(_ destination: URL, _ body: ((Data) throws -> Void) throws -> Void) throws {
        throw SanctuaryError.deviceStorage
    }
    func newFile() throws -> URL { try files.newFile() }
    func rename(_ url: URL, to name: String) throws -> URL { try files.rename(url, to: name) }
    func remove(_ url: URL) { files.remove(url) }
    func removeAll() { files.removeAll() }
}

@Suite struct RestoreOverMobileDataTests {
    @Test func restore_HeldBack_FetchesNothing() async throws {
        let world = PhotoWorld()
        world.rule.held.value = true
        let items = BackedUpItem.grouping([Sample.remoteFile(name: "a.heic")])
        await #expect(throws: SanctuaryError.wifiRequired) { try await world.restores.restore(items) { _ in } }
        #expect(world.photos.added.value.isEmpty)
    }
}

@Suite struct RestoreOtherFilesTests {
    @Test func restore_NotAPhotoOrVideo_IsLeftOutAndCounted() async throws {
        let world = PhotoWorld()
        let result = try await world.restores.restore(BackedUpItem.grouping([Sample.remoteFile()])) { _ in }
        #expect(result == RestoreResult(notMedia: 1) && world.photos.added.value.isEmpty)
    }
}

@Suite struct PickedItemTests {
    private let world = PhotoWorld()

    @Test func originals_LivePhoto_AreBothPartsAsAutomaticBackupSendsThem() async throws {
        world.photos.take("a", at: 100, live: true)
        let files = try await world.picking.originals(ofItem: "a")

        #expect(files.map(\.name) == ["a.heic", "a.mov"])
        #expect(files.map(\.url.lastPathComponent) == ["a.heic", "a.mov"])
        #expect(files[0].groupID != nil && files[0].groupID == files[1].groupID)
        #expect(files.allSatisfy { $0.takenAt == Date(timeIntervalSince1970: 100) })
    }

    @Test(arguments: [(PhotoAccess.denied, "a"), (.notAsked, "a"), (.limited, "not selected")])
    func originals_ItemTheAppMayNotSee_AreNone(access: PhotoAccess, id: String) async throws {
        world.photos.take("a", at: 100)
        world.photos.granted.value = access
        #expect(try await world.picking.originals(ofItem: id).isEmpty)
    }

    @Test func originals_PartCannotBeRead_KeepsNoCopy() async {
        world.photos.take("a", at: 100, live: true)
        world.photos.contents.change { $0["a \(PhotoResource.Kind.pairedVideo.rawValue)"] = nil }
        world.photos.unavailable.value = ["a"]
        await #expect(throws: SanctuaryError.photoUnavailable) { try await world.picking.originals(ofItem: "a") }
        #expect(world.temporaryFiles.allSatisfy { !$0.hasSuffix(".heic") })
    }

    private func pick(_ id: String) async throws -> FileToUpload {
        try #require(try await world.picking.originals(ofItem: id).first)
    }

    @Test func existing_SameContent_IsFoundOnTheServerAndInRecentlyDeleted() async throws {
        world.photos.take("a", at: 100)
        #expect(try await world.picking.existing(try await pick("a")) == nil)

        _ = try await world.run()
        let found = try await world.picking.existing(try await pick("a"))
        #expect(found?.name == "a.heic" && found?.eraseAt == nil)

        try await world.backup.remove(BackedUpItem.grouping([try #require(found)])[0])
        #expect(try await world.picking.existing(try await pick("a"))?.eraseAt != nil)
    }

    @Test func upload_ThenAutomaticBackup_SendsItOnce() async throws {
        world.photos.take("a", at: 100)
        _ = try await world.picking.upload(try await pick("a")) { _ in }
        _ = try await world.run()
        #expect(world.server.stored.value.count == 1)
    }

    @Test func upload_SameContentAgain_UsesTheSameID() async throws {
        world.photos.take("a", at: 100)
        let first = try await world.picking.upload(try await pick("a")) { _ in }
        let second = try await world.picking.upload(try await pick("a")) { _ in }
        #expect(first.id == second.id && world.server.stored.value.count == 1)
    }

    @Test func upload_RememberedIDIsUsedUp_TakesAnother() async throws {
        world.photos.take("a", at: 100)
        let used = UUID()
        let file = try await pick("a")
        try world.uploadIds.save(used, for: try await world.checksums.checksum(of: file.url))
        world.server.passing.value = [.uploadDamaged]

        let stored = try await world.picking.upload(file) { _ in }

        #expect(stored.id != used)
        #expect(try world.uploadIds.load().values.contains(stored.id))
    }
}

@Suite struct ThumbnailTests {
    private let world = PhotoWorld()

    private var pictures: [Data] {
        world.server.pictures.value.values.map(\.content).sorted { $0.lexicographicallyPrecedes($1) }
    }

    @Test func run_ServerKeepsThumbnails_SendsOneForEachFile() async throws {
        world.server.keepsThumbnails.value = true
        world.photos.take("a", at: 100)
        _ = try await world.run()
        #expect(pictures == [Data("picture a".utf8)])
    }

    @Test func run_BackedUpBeforeThumbnails_SendsThemLater() async throws {
        world.photos.take("a", at: 100)
        world.photos.take("b", at: 200)
        _ = try await world.run()
        #expect(pictures.isEmpty)

        world.server.keepsThumbnails.value = true
        // Gone from the device, but its picture was kept.
        world.photos.library.change { $0.removeAll { $0.id == "b" } }
        _ = try await world.run()
        #expect(pictures == [Data("picture a".utf8), Data("picture b".utf8)])
    }

    @Test func run_ThumbnailRefused_StillBacksUp() async throws {
        world.server.keepsThumbnails.value = true
        world.server.pictureRefused.value = .serverStorageFull
        world.photos.take("a", at: 100)
        let (outcome, status) = try await world.run()
        #expect(outcome == .finished && status.backedUp == 1 && status.failed == 0)
    }

    @Test(arguments: [(false, [false]), (true, [Bool]())])
    func run_MobileData_SendsThumbnailsOnlyWithWiFiOnlyOff(wifiOnly: Bool, sent: [Bool]) async throws {
        world.photos.take("a", at: 100)
        _ = try await world.run()
        // Backed up before the server kept thumbnails, and now on mobile data.
        world.server.keepsThumbnails.value = true
        world.network.expensive.value = true
        _ = try await world.run(BackupSettings(isOn: true, wifiOnly: wifiOnly))
        #expect(world.server.picturesSent.value == sent)
    }

    @Test(arguments: [true, false])
    func upload_Picked_ThumbnailFollowsWiFiOnly(wifiOnly: Bool) async throws {
        world.server.keepsThumbnails.value = true
        world.rule.unmetered.value = wifiOnly
        world.photos.take("a", at: 100)
        let file = try #require(try await world.picking.originals(ofItem: "a").first)
        _ = try await world.picking.upload(file) { _ in }
        #expect(world.server.picturesSent.value == [wifiOnly])
    }

    @Test func upload_Picked_SendsItsThumbnail() async throws {
        world.server.keepsThumbnails.value = true
        world.photos.take("a", at: 100)
        let file = try #require(try await world.picking.originals(ofItem: "a").first)
        _ = try await world.picking.upload(file) { _ in }
        #expect(pictures == [Data("picture a".utf8)])
    }

    @Test(arguments: [(Bool?.none, 0), (true, 0), (false, 1)])
    func share_OnlyWhenTheServerHasNone(has: Bool?, sent: Int) async {
        let file = Sample.remoteFile()
        var stored = file
        stored.hasThumbnail = has
        world.thumbnails.save(Data("p".utf8), for: FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256), month: nil)
        let access = Access(server: Sample.server, accessToken: "a")
        #expect(await world.sharer.share(stored, ofItem: nil, to: access, unmeteredOnly: false))
        #expect(pictures.count == sent)
    }

    @Test(arguments: [nil, Data(count: 256 * 1024 + 1)])
    func share_NoUsablePicture_SendsNothing(picture: Data?) async {
        var file = Sample.remoteFile()
        file.hasThumbnail = false
        if let picture {
            world.thumbnails.save(picture, for: FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256), month: nil)
        }
        let access = Access(server: Sample.server, accessToken: "a")
        #expect(await world.sharer.share(file, ofItem: nil, to: access, unmeteredOnly: false))
        #expect(pictures.isEmpty)
    }

    @Test(arguments: [true, false])
    func thumbnail_NotOnTheDevice_ComesFromTheServerAndIsKept(wifiOnly: Bool) async throws {
        world.rule.unmetered.value = wifiOnly
        var file = Sample.remoteFile()
        file.hasThumbnail = true
        world.server.pictures.value[file.id] = SealedRecord(content: Data("server".utf8))
        let item = BackedUpItem.grouping([file])[0]

        #expect(await world.device.thumbnail(of: item, onDeviceAs: nil) == Data("server".utf8))
        #expect(await world.device.thumbnail(of: item, onDeviceAs: nil) == Data("server".utf8))
        #expect(world.server.picturesAsked.value == [wifiOnly])
    }

    @Test func thumbnail_ServerCannotBeReached_IsNone() async {
        var file = Sample.remoteFile()
        file.hasThumbnail = true
        world.server.pictureRefused.value = .unreachable
        #expect(await world.device.thumbnail(of: BackedUpItem.grouping([file])[0], onDeviceAs: nil) == nil)
    }
}

@Suite struct PickedFolderTests {
    private let world = PhotoWorld()

    @Test func upload_InAChosenFolder_KeepsItThere() async throws {
        world.photos.take("a", at: 100)
        var file = try #require(try await world.picking.originals(ofItem: "a").first)
        file.folder = "Family/Scans"
        #expect(try await world.picking.upload(file) { _ in }.folder == "Family/Scans")
    }

    @Test func upload_Picked_CountsAsOnTheDevice() async throws {
        world.photos.take("a", at: 100)
        let file = try #require(try await world.picking.originals(ofItem: "a").first)
        let stored = try await world.picking.upload(file) { _ in }
        let item = BackedUpItem.grouping([stored])[0]
        #expect(try await world.device.presence(of: [item]).onDevice == [item.id: "a"])
    }

    @Test func existing_AlreadyThere_CountsAsOnTheDevice() async throws {
        world.photos.take("a", at: 100)
        let first = try #require(try await world.picking.originals(ofItem: "a").first)
        _ = try await world.picking.upload(first) { _ in }
        try FileManager.default.removeItem(at: world.root.appending(path: "state/checksums"))
        let again = try #require(try await world.picking.originals(ofItem: "a").first)
        #expect(try await world.picking.existing(again) != nil)
        #expect(try world.cache.load().count == 1)
    }

    @Test(arguments: [[String]?.none, ["Family"]])
    func folders_AreTheServers(folders: [String]?) async throws {
        world.server.folderList.value = folders
        #expect(try await world.picking.folders() == folders)
    }
}

extension FakePhotos {
    /// Undoes an item's edit, as "Revert" in Photos does.
    func revert(_ id: String) {
        library.change { library in
            let at = library.firstIndex { $0.id == id }!
            let item = library[at]
            library[at] = PhotoItem(
                id: id, takenAt: item.takenAt, changedAt: Date(timeIntervalSince1970: 5000),
                resources: item.resources.filter { $0.kind.original == nil })
        }
    }
}
