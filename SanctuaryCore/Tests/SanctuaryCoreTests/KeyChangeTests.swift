import Foundation
import Testing

@testable import SanctuaryCore

private let crypto = ToyCrypto()
private let old = AgeIdentity(secret: Data(repeating: 7, count: 32))
private let new = AgeIdentity(secret: Data(repeating: 9, count: 32))
private let oldKey = try! old.recipient(crypto).text
private let newKey = try! new.recipient(crypto).text

/// A file, its thumbnail and a deleted contact, as the server holds them for one key.
private struct Stored {
    let folder = TemporaryFolder()
    let content = Data("a photo".utf8)
    let fileID = UUID()
    let recordID = UUID()
    var sealedFile: Vault.Sealed
    var sealedContent: Data
    var thumbnail: SealedRecord
    var record: SealedRecord
    var remote: RemoteFile
    var files: DiskLocalFileAccessor { DiskLocalFileAccessor(root: folder.url) }

    init(takenAt: Date? = Sample.now, folderName: String? = nil) throws {
        let files = DiskLocalFileAccessor(root: folder.url)
        let vault = Vault(identity: old, crypto: crypto, files: files, makeSha256: { TestSha256() }, timeZone: .gmt)
        let url = try files.newFile()
        try content.write(to: url)
        var picked = FileToUpload(id: fileID, url: url, name: "IMG_1.jpg", contentType: "image/jpeg", takenAt: takenAt)
        picked.folder = folderName
        sealedFile = try vault.seal(
            picked, checksum: FileChecksum(sizeBytes: Int64(content.count), sha256: content.testSha256))
        sealedContent = try Data(contentsOf: sealedFile.file.url)
        remote = RemoteFile(
            id: fileID, name: "", contentType: "application/octet-stream", sizeBytes: sealedFile.checksum.sizeBytes,
            sha256: sealedFile.checksum.sha256, uploadedAt: Sample.now, contentTag: sealedFile.file.contentTag
        ).with(key: sealedFile.file.key, info: sealedFile.file.info)
        thumbnail = try vault.sealThumbnail(Data("small".utf8), of: remote)
        record = try vault.sealRecord(Data("{}".utf8), .contacts, id: recordID, editedAt: Sample.now)
    }

    func vault(_ identity: AgeIdentity, previous: AgeIdentity? = nil) -> Vault {
        Vault(identity: identity, previous: previous, crypto: crypto, files: files, makeSha256: { TestSha256() })
    }

    /// A stored folder's name, as the web app writes it.
    func folderEntry() throws -> ReplacementPage.Folder {
        var encryptor = try AgeEncryptor(recipient: old.recipient(crypto), crypto: crypto)
        var info = Data()
        try encryptor.update(Data(#"{"path":"Family/Scans"}"#.utf8)) { info.append($0) }
        try encryptor.finish { info.append($0) }
        return .init(id: recordID, info: info, sha256: info.testSha256.hex)
    }

    /// What the server lists for the swap.
    var page: ReplacementPage {
        let parts = AgeFormat.split(sealedContent)!
        let picture = AgeFormat.split(thumbnail.content)!
        let contact = AgeFormat.split(record.content)!
        let time = Sample.now.formatted(.iso8601)
        let later = Sample.now.addingTimeInterval(60)
        let version = ReplacementPage.Version(
            entryId: UUID(), kind: .contacts, id: recordID, editedAt: time, contentEditedAt: time,
            header: contact.header, payloadSha256: contact.payload.testSha256.hex, code: record.code)
        return ReplacementPage(
            files: [
                .init(
                    id: fileID, sha256: remote.sha256.hex, header: parts.header, info: remote.info!,
                    contentTag: remote.contentTag!.hex)
            ],
            thumbnails: [
                .init(
                    fileId: fileID, header: picture.header, payloadSha256: picture.payload.testSha256.hex,
                    code: thumbnail.code)
            ],
            records: [
                .init(
                    kind: .contacts, id: recordID, editedAt: later.formatted(.iso8601), contentEditedAt: time,
                    deleted: true, header: contact.header, payloadSha256: contact.payload.testSha256.hex,
                    code: record.code, deleteCode: vault(old).deleteCode(.contacts, id: recordID, editedAt: later))
            ],
            replaced: [version], next: nil)
    }
}

private var engine: DefaultRekeyEngine {
    DefaultRekeyEngine(
        crypto: crypto, files: DiskLocalFileAccessor(root: FileManager.default.temporaryDirectory),
        makeSha256: { TestSha256() })
}

@Suite struct FileDetailsTests {
    @Test func reveal_FillsInWhatTheServerIsNotTold() throws {
        let stored = try Stored()
        let shown = stored.vault(old).reveal(stored.remote)
        #expect(shown.name == "IMG_1.jpg" && shown.contentType == "image/jpeg" && !shown.isUnreadable)
        #expect(shown.takenAt == Sample.now && shown.takenMonth?.count == 7)
        #expect(shown.folder == shown.takenMonth?.replacingOccurrences(of: "-", with: "/"))
        #expect(shown.original == FileChecksum(sizeBytes: 7, sha256: stored.content.testSha256))
        #expect(stored.remote.info!.range(of: Data("IMG_1".utf8)) == nil)

        let chosen = try Stored(takenAt: nil, folderName: "Family")
        #expect(chosen.vault(old).reveal(chosen.remote).folder == "Family")
        let undated = try Stored(takenAt: nil)
        #expect(undated.vault(old).reveal(undated.remote).folder == "Undated")
    }

    @Test func reveal_DetailsThatDoNotFit_AreMarkedUnreadable() throws {
        let stored = try Stored()
        var moved = stored.remote
        moved.contentTag = Data(repeating: 1, count: 32)
        #expect(stored.vault(old).reveal(moved).isUnreadable)
        #expect(stored.vault(new).reveal(stored.remote).isUnreadable)
        // While a key is being replaced, the one before still reads what is left on it.
        #expect(!stored.vault(new, previous: old).reveal(stored.remote).isUnreadable)
    }

    @Test func open_FileNotYetConverted_IsTakenOnlyWithItsTag() throws {
        let stored = try Stored()
        let copy = try stored.files.newFile()
        try stored.content.write(to: copy)
        var file = stored.remote.with(key: nil, info: nil)
        #expect(try stored.vault(old).open(copy, of: file) == copy)
        file.contentTag = nil
        #expect(throws: SanctuaryError.downloadDamaged) { _ = try stored.vault(old).open(copy, of: file) }
    }
}

@Suite struct RekeyTests {
    @Test func move_LocksEverythingToTheNewKey() throws {
        let stored = try Stored()
        let page = stored.page
        let moved = engine.move(page, from: old, to: new, publicKey: newKey)
        #expect(moved.failed.isEmpty && moved.set.count == 4 && moved.set.key == newKey)

        // The new header with the content as it was is what the server then holds.
        var file = stored.remote.with(key: newKey, info: moved.set.files[0].info)
        file.contentTag = Data(hex: moved.set.files[0].contentTag)
        let vault = stored.vault(new)
        #expect(!vault.reveal(file).isUnreadable)
        let copy = try stored.files.newFile()
        try (moved.set.files[0].header + AgeFormat.split(stored.sealedContent)!.payload).write(to: copy)
        #expect(try Data(contentsOf: vault.open(copy, of: file)) == stored.content)

        let picture = SealedRecord(
            content: moved.set.thumbnails[0].header + AgeFormat.split(stored.thumbnail.content)!.payload, key: newKey,
            code: moved.set.thumbnails[0].code)
        #expect(try vault.openThumbnail(picture, of: file) == Data("small".utf8))

        let record = moved.set.records[0]
        let later = Sample.now.addingTimeInterval(60)
        let kept = SyncRecord(
            id: stored.recordID, version: 1, editedAt: later,
            content: record.header + AgeFormat.split(stored.record.content)!.payload, deletedAt: later,
            contentEditedAt: Sample.now, key: newKey, code: record.code, deleteCode: record.deleteCode)
        #expect(try vault.openRecord(kept, .contacts) == Data("{}".utf8))
        #expect(vault.isSignedDelete(kept, .contacts))
    }

    @Test func move_StoredFolder_IsLockedToTheNewKey() throws {
        let stored = try Stored()
        var page = stored.page
        let entry = try stored.folderEntry()
        page.folders = [entry]
        let moved = engine.move(page, from: old, to: new, publicKey: newKey)
        let folder = try #require(moved.set.folders.first)
        #expect(folder.id == entry.id && folder.sha256 == entry.sha256 && moved.set.count == 5)
        #expect(try stored.vault(new).folderPath(folder.info, key: newKey) == "Family/Scans")
        #expect(throws: (any Error).self) { try stored.vault(old).folderPath(folder.info, key: nil) }
    }

    @Test func move_StoredFolderNotOfThisKeyOrDamaged_IsLeftAndNamed() throws {
        let stored = try Stored()
        var page = stored.page
        let entry = try stored.folderEntry()
        page.folders = [.init(id: entry.id, info: entry.info, sha256: "00")]
        #expect(engine.move(page, from: old, to: new, publicKey: newKey).failed.map(\.type) == [.folder])
        page.folders = [entry]
        #expect(engine.move(page, from: new, to: old, publicKey: oldKey).failed.map(\.type).contains(.folder))
    }

    @Test func move_WhatDoesNotCheckOut_IsLeftAndNamed() throws {
        let stored = try Stored()
        // Nothing here was made with this key.
        let moved = engine.move(stored.page, from: new, to: old, publicKey: oldKey)
        #expect(moved.set.count == 0)
        #expect(moved.failed.map(\.type) == [.file, .thumbnail, .record, .replaced])
    }

    @Test func rekey_HeaderThatWasChanged_IsRefused() throws {
        let stored = try Stored()
        var header = AgeFormat.split(stored.sealedContent)!.header
        header[header.count - 2] ^= 1
        #expect(throws: SanctuaryError.decryptionFailed) {
            _ = try AgeFormat.rekey(header: header, from: old, to: new.recipient(crypto), crypto: crypto)
        }
        #expect(AgeFormat.split(Data("no header".utf8)) == nil)
    }

    @Test func codes_CoverWhatTheServerMade() throws {
        let time = Sample.now.formatted(.iso8601)
        let id = UUID()
        let hash = Data("p".utf8).testSha256.hex
        let page = UnsignedPage(
            thumbnails: [.init(fileId: id, payloadSha256: hash)],
            records: [
                .init(kind: .events, id: id, editedAt: time, contentEditedAt: time, deleted: true, payloadSha256: hash)
            ],
            replaced: [
                .init(entryId: id, kind: .events, id: id, editedAt: time, contentEditedAt: nil, payloadSha256: hash)
            ], next: nil)
        let codes = try engine.codes(for: page, with: old, publicKey: oldKey)
        #expect(codes.key == oldKey && codes.thumbnails[0].code.count == 64)
        #expect(codes.records[0].deleteCode != nil && codes.records[0].code == codes.replaced[0].code)
    }

    @Test func tag_IsTheOneUploadsGet() throws {
        let stored = try Stored()
        let plain = RemoteFile(
            id: stored.fileID, name: "a", contentType: "image/jpeg", sizeBytes: 7,
            sha256: stored.content.testSha256, uploadedAt: Sample.now)
        #expect(engine.tag(plain, for: old).contentTag == stored.remote.contentTag!.hex)
    }
}

private final class FakeChangeServer: KeyChangeAccessor, AccountKeyAccessor {
    let state = Shared(KeyChangeProgress(state: .off))
    let publicKey = Shared<String?>(nil)
    let calls = Shared<[String]>([])
    let pages = Shared<[ReplacementPage]>([])
    let missingTags = Shared(0)
    let onOtherKey = Shared(OtherKeyItems(files: [], records: [], replaced: []))

    /// Requests the server carries out whose answer never arrives.
    let lost = Shared<Set<String>>([])

    private func note(_ call: String) { calls.change { $0.append(call) } }
    private func answer(_ call: String) throws {
        if lost.value.contains(call) { throw SanctuaryError.unreachable }
    }

    func progress(on server: URL, accessToken: String) async throws -> KeyChangeProgress? { state.value }
    func setContentTags(_ tags: [FileContentTag], publicKey: String, on server: URL, accessToken: String) async throws {
        note("tags \(tags.count)")
    }
    func unsigned(after: String?, on server: URL, accessToken: String) async throws -> UnsignedPage {
        UnsignedPage(
            thumbnails: [.init(fileId: UUID(), payloadSha256: "00")], records: [], replaced: [], next: nil)
    }
    func sendCodes(_ codes: CodeSet, on server: URL, accessToken: String) async throws {
        note("codes")
        state.value = KeyChangeProgress(state: .on)
        try answer("codes")
    }
    func replaceKey(with publicKey: String, on server: URL, accessToken: String) async throws {
        note("replace")
        state.value = KeyChangeProgress(state: .replacing, previousKey: self.publicKey.value)
        self.publicKey.value = publicKey
        try answer("replace")
    }
    func cancelReplacement(on server: URL, accessToken: String) async throws {
        note("cancel")
        // Left as it was unless a test is about the lost answer, so that others can go on to move things.
        guard lost.value.contains("cancel") else { return }
        publicKey.value = state.value.previousKey ?? publicKey.value
        state.value = KeyChangeProgress(state: .on)
        try answer("cancel")
    }
    func replacementItems(after: String?, on server: URL, accessToken: String) async throws -> ReplacementPage {
        pages.value[0]
    }
    func sendReplacement(_ items: ReplacementSet, on server: URL, accessToken: String) async throws {
        note("moved \(items.count)")
        state.value = KeyChangeProgress(state: .on)
        try answer("moved")
    }
    func otherKeyItems(on server: URL, accessToken: String) async throws -> OtherKeyItems {
        onOtherKey.value
    }
    func publicKey(on server: URL, accessToken: String) async throws -> ServerKey {
        publicKey.value.map(ServerKey.key) ?? .none
    }
    func setPublicKey(_ publicKey: String, on server: URL, accessToken: String) async throws {
        if missingTags.value > 0 {
            missingTags.change { $0 -= 1 }
            throw SanctuaryError.contentTagsMissing
        }
        note("key")
        self.publicKey.value = publicKey
        try answer("key")
    }
}

@Suite struct KeyChangeManagerTests {
    private let server = FakeChangeServer()
    private let files = FakeRemoteFiles()
    private let keys = FakeKeys()
    private let folder = TemporaryFolder()

    private var manager: DefaultKeyChangeManager {
        DefaultKeyChangeManager(
            accessTokens: FakeAccess(), accountKeys: server, changes: server, remoteFiles: files,
            records: HTTPRemoteRecordAccessor(http: HTTPClient()), keys: keys, rekeying: engine,
            uploadIds: DiskUploadIdAccessor(file: folder.url.appending(path: "ids")),
            accounts: FakeAccounts(Sample.account()), crypto: crypto)
    }

    private var started: String? { keys.started.value[Sample.server] }

    @Test func encrypt_EmptyAccount_LeavesNothingToSignLater() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [], next: nil), count: 8)
        server.state.value = KeyChangeProgress(state: .on)
        try await manager.encrypt(with: old.text)
        #expect(server.calls.value == ["key"] && started == nil)
        #expect(keys.choices.value[Sample.server] == .on(publicKey: oldKey))

        server.state.value = KeyChangeProgress(state: .signing)
        let change = try #require(try await manager.advance())
        #expect(change.needsSigningConsent && !server.calls.value.contains("codes"))

        try await manager.consentToSigning()
        #expect(try await manager.advance()?.progress.state == .on)
        #expect(server.calls.value.contains("codes") && started == nil)
    }

    @Test func encrypt_OnlyContactsAndEventsToConvert_SignsThemWithoutAsking() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [], next: nil), count: 8)
        server.state.value = KeyChangeProgress(state: .converting)
        try await manager.encrypt(with: old.text)
        #expect(started == oldKey)

        server.state.value = KeyChangeProgress(state: .signing)
        #expect(try await manager.advance()?.progress.state == .on)
    }

    @Test func encrypt_AccountWithFiles_TagsThemAndSignsOnce() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [Sample.remoteFile()], next: nil), count: 8)
        server.missingTags.value = 1
        try await manager.encrypt(with: old.text)
        #expect(server.calls.value == ["tags 1", "tags 1", "key"] && started == oldKey)

        server.state.value = KeyChangeProgress(state: .signing)
        #expect(try await manager.advance()?.progress.state == .on)
        #expect(started == nil)
        server.state.value = KeyChangeProgress(state: .signing)
        #expect(try await manager.advance()?.needsSigningConsent == true)
    }

    @Test func replaceKey_MovesWhatIsThere_AndCanBeCancelled() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [], next: nil), count: 8)
        try await manager.encrypt(with: old.text)
        server.pages.value = [try Stored().page]

        try await manager.replaceKey(with: new.text)
        #expect(keys.previous.value[Sample.server] == oldKey)
        try await manager.cancelReplacement()
        #expect(keys.choices.value[Sample.server] == .on(publicKey: oldKey))
        #expect(keys.previous.value[Sample.server] == newKey)

        try keys.save(.on(publicKey: newKey), for: Sample.server)
        let change = try #require(try await manager.advance())
        #expect(change.progress.state == .on && change.unverified.isEmpty && change.others == nil)
        #expect(server.calls.value.suffix(3) == ["replace", "cancel", "moved 4"])
        #expect(keys.previous.value[Sample.server] == nil)
    }

    @Test func cancelledSwap_ItemsLeftOnTheDroppedKey_CanStillBeOpened() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [], next: nil), count: 8)
        try await manager.encrypt(with: old.text)
        try await manager.replaceKey(with: new.text)
        try await manager.cancelReplacement()
        server.state.value = KeyChangeProgress(state: .on)
        server.onOtherKey.value = OtherKeyItems(files: [.init(id: UUID(), key: newKey)], records: [], replaced: [])

        #expect(try await manager.advance()?.others != nil)
        #expect(keys.previous.value[Sample.server] == newKey)
    }

    @Test func turningOn_LastAnswersLost_StillEndsOn() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [Sample.remoteFile()], next: nil), count: 8)
        server.lost.value = ["key", "codes"]
        try await manager.encrypt(with: old.text)
        #expect(keys.choices.value[Sample.server] == .on(publicKey: oldKey))

        server.state.value = KeyChangeProgress(state: .signing)
        #expect(try await manager.advance()?.progress.state == .on)
    }

    @Test func swapAndCancel_LastAnswersLost_EndWithTheKeyTheServerHas() async throws {
        files.pages.value = Array(repeating: RemoteFilePage(files: [], next: nil), count: 8)
        try await manager.encrypt(with: old.text)
        server.pages.value = [try Stored().page]
        server.lost.value = ["replace", "moved", "cancel"]

        try await manager.replaceKey(with: new.text)
        #expect(keys.choices.value[Sample.server] == .on(publicKey: newKey))
        try await manager.cancelReplacement()
        #expect(keys.choices.value[Sample.server] == .on(publicKey: oldKey))

        try await manager.replaceKey(with: new.text)
        #expect(try await manager.advance()?.progress.state == .on)
        #expect(keys.choices.value[Sample.server] == .on(publicKey: newKey))
        #expect(try keys.identity(for: newKey) == new.text)
    }

    @Test func erase_Folder_RemovesItsStoredNameOnly() async throws {
        let id = UUID()
        try await manager.erase(.init(type: .folder, id: id, reason: "corrupt"))
        #expect(files.deletedFolders.value == [id])
    }

    @Test func replaceKey_WithTheSameOrWithoutTheOldKey_IsRefused() async throws {
        await #expect(throws: SanctuaryError.invalidKey) { try await manager.replaceKey(with: new.text) }
        try keys.save(.on(publicKey: oldKey), for: Sample.server)
        await #expect(throws: SanctuaryError.invalidKey) { try await manager.replaceKey(with: old.text) }
        await #expect(throws: SanctuaryError.encryptionNotSetUp) { try await manager.replaceKey(with: new.text) }
        await #expect(throws: SanctuaryError.encryptionNotSetUp) { try await manager.cancelReplacement() }
        await #expect(throws: SanctuaryError.invalidKey) { try await manager.encrypt(with: "hello") }
    }
}
