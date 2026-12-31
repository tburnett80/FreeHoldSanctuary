import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)
import CryptoKit
#endif

/// Every set of primitives the format is tested with: the stand-in everywhere, and Apple's where there is one.
private let primitives: [any CryptoPrimitives] = {
    #if canImport(CryptoKit)
    [ToyCrypto(), CryptoKitPrimitives()]
    #else
    [ToyCrypto()]
    #endif
}()

private func patterned(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
}

private func encrypt(
    _ data: Data, for identity: AgeIdentity, _ crypto: any CryptoPrimitives, pieces: Int = 1_000_000,
    secrets: AgeFormat.Secrets = .random()
) throws -> Data {
    var encryptor = try AgeEncryptor(recipient: identity.recipient(crypto), crypto: crypto, secrets: secrets)
    var sealed = Data()
    for start in stride(from: 0, to: data.count, by: pieces) {
        try encryptor.update(Data(data[start..<min(start + pieces, data.count)])) { sealed.append($0) }
    }
    try encryptor.finish { sealed.append($0) }
    return sealed
}

private func decrypt(
    _ sealed: Data, with identity: AgeIdentity, _ crypto: any CryptoPrimitives, pieces: Int = 1_000_000
) throws -> Data {
    var decryptor = AgeDecryptor(identity: identity, crypto: crypto)
    var opened = Data()
    for start in stride(from: 0, to: sealed.count, by: pieces) {
        try decryptor.update(Data(sealed[start..<min(start + pieces, sealed.count)])) { opened.append($0) }
    }
    try decryptor.finish { opened.append($0) }
    return opened
}

@Suite struct AgeFormatTests {
    private let identity = AgeIdentity(secret: Data((1...32).map { $0 }))

    @Test(arguments: [0, 1, 65_535, 65_536, 65_537, 131_072, 200_000])
    func encrypted_AnyLength_ComesBackIdentical(count: Int) throws {
        for crypto in primitives {
            let content = patterned(count)
            let sealed = try encrypt(content, for: identity, crypto, pieces: 7_000)
            #expect(try decrypt(sealed, with: identity, crypto, pieces: 33) == content)
            #expect(sealed.starts(with: Data("age-encryption.org/v1\n-> X25519 ".utf8)))
        }
    }

    @Test func decrypt_DamagedCutShortOrForAnotherKey_Fails() throws {
        for crypto in primitives {
            let sealed = try encrypt(patterned(100_000), for: identity, crypto)
            var flipped = sealed
            flipped[flipped.count - 40] ^= 1
            var header = sealed
            header[30] ^= 1
            let other = AgeIdentity.random()

            for bad in [flipped, header, Data(sealed.prefix(sealed.count - 1)), Data(sealed.prefix(65_700)),
                Data(sealed.prefix(50)), Data(repeating: 1, count: 70_000)]
            {
                #expect(throws: SanctuaryError.decryptionFailed) { try decrypt(bad, with: identity, crypto) }
            }
            #expect(throws: SanctuaryError.decryptionFailed) { try decrypt(sealed, with: other, crypto) }
        }
    }

    @Test func keys_WrittenAndRead_AreTheSame() throws {
        let identity = AgeIdentity.random()
        let file = "# public key: x\n\n  \(identity.text)  \n"
        #expect(identity.text.hasPrefix("AGE-SECRET-KEY-1"))
        #expect(AgeIdentity(file) == identity)
        // What a single-line field makes of a pasted file.
        for breaks in [" ", ""] {
            #expect(AgeIdentity(file.replacingOccurrences(of: "\n", with: breaks)) == identity)
        }
        #expect(AgeIdentity(identity.text.lowercased()) == identity)
        let wrong = identity.text.hasSuffix("Q") ? "P" : "Q"
        #expect(AgeIdentity(String(identity.text.dropLast()) + wrong) == nil)
        #expect(AgeIdentity("age1qqqq") == nil && AgeIdentity("") == nil)
        for crypto in primitives {
            let recipient = try identity.recipient(crypto)
            #expect(recipient.text.hasPrefix("age1") && recipient.text.count == 62)
            #expect(AgeRecipient(recipient.text) == recipient)
        }
        #expect(AgeRecipient("AGE1x") == nil && AgeRecipient("Age1qqq") == nil)
    }

    /// From BIP 173.
    @Test func bech32_KnownVector_Matches() {
        #expect(Bech32.encode(Data(), prefix: "a") == "a12uel5l")
        #expect(Bech32.decode("A12UEL5L", prefix: "a") == Data())
    }
}

@Suite struct VaultTests {
    private let folder = TemporaryFolder()
    private var files: DiskLocalFileAccessor { DiskLocalFileAccessor(root: folder.url) }

    private func file(_ content: Data) throws -> (FileToUpload, FileChecksum) {
        let url = try files.newFile()
        try content.write(to: url)
        return (
            FileToUpload(url: url, name: "a.mov", contentType: "video/quicktime"),
            FileChecksum(sizeBytes: Int64(content.count), sha256: content.testSha256))
    }

    private func record(_ sealed: Vault.Sealed) -> RemoteFile {
        RemoteFile(
            id: sealed.file.id, name: sealed.file.name, contentType: sealed.file.contentType,
            sizeBytes: sealed.checksum.sizeBytes, sha256: sealed.checksum.sha256, uploadedAt: Sample.now,
            contentTag: sealed.file.contentTag).with(key: sealed.file.key, info: sealed.file.info)
    }

    @Test func seal_SameContent_GivesTheSameBytesAndIsRecognised() throws {
        for crypto in primitives {
            let vault = try FixedVaults(files: files, crypto: crypto).current()
            let content = patterned(150_000)
            let (file, checksum) = try file(content)

            let first = try vault.seal(file, checksum: checksum)
            let second = try vault.seal(file, checksum: checksum)

            #expect(first.isCopy && first.checksum == second.checksum)
            #expect(try Data(contentsOf: first.file.url) == Data(contentsOf: second.file.url))
            #expect(vault.mark(of: record(first)) == vault.mark(checksum))
            #expect(vault.mark(checksum) != checksum)

            let original = try vault.open(first.file.url, of: record(first))
            #expect(try Data(contentsOf: original) == content)
        }
    }

    @Test func seal_FileThatChanged_IsNotSent() throws {
        let vault = try FixedVaults(files: files).current()
        let (file, _) = try file(Data("new".utf8))
        let stale = FileChecksum(sizeBytes: 3, sha256: Data("old".utf8).testSha256)
        #expect(throws: SanctuaryError.uploadDamaged) { _ = try vault.seal(file, checksum: stale) }
        #expect(folder.fileCount == 1)
    }

    @Test func open_ContentThatIsNotTheOneSent_IsRefused() throws {
        let vault = try FixedVaults(files: files).current()
        let (file, checksum) = try file(Data("one".utf8))
        let (other, otherChecksum) = try self.file(Data("two".utf8))
        var swapped = record(try vault.seal(file, checksum: checksum))
        let sealed = try vault.seal(other, checksum: otherChecksum)

        #expect(throws: SanctuaryError.downloadDamaged) { _ = try vault.open(sealed.file.url, of: swapped) }
        swapped.contentTag = nil
        #expect(throws: SanctuaryError.downloadDamaged) { _ = try vault.open(sealed.file.url, of: swapped) }
    }

    private func picture(of file: String) -> RemoteFile {
        RemoteFile(
            id: UUID(), name: "a.jpg", contentType: "image/jpeg", sizeBytes: 1, sha256: Data(), uploadedAt: Sample.now,
            contentTag: Data(file.utf8).testSha256)
    }

    /// Anyone who has the public key, as the server does.
    private func forged(_ content: Data) throws -> Data {
        let identity = AgeIdentity(secret: Data(repeating: 7, count: 32))
        var encryptor = try AgeEncryptor(recipient: identity.recipient(ToyCrypto()), crypto: ToyCrypto())
        var sealed = Data()
        try encryptor.update(content) { sealed.append($0) }
        try encryptor.finish { sealed.append($0) }
        return sealed
    }

    @Test func pictures_Sealed_OpenOnlyForTheirOwnFile() throws {
        let on = try FixedVaults(files: files).current()
        let off = try PlainVaults(files: files).current()
        var (mine, other) = (picture(of: "mine"), picture(of: "other"))
        mine.key = on.publicKey
        other.key = on.publicKey
        let pixels = patterned(5_000)
        let sealed = try on.sealThumbnail(pixels, of: mine)

        #expect(sealed.content != pixels && sealed.key == on.publicKey)
        #expect(try on.openThumbnail(sealed, of: mine) == pixels)
        #expect(throws: SanctuaryError.notFromThisKey) { _ = try on.openThumbnail(sealed, of: other) }
        for made in [sealed.code, nil] {
            let swapped = SealedRecord(content: try forged(pixels), key: sealed.key, code: made)
            #expect(throws: SanctuaryError.notFromThisKey) { _ = try on.openThumbnail(swapped, of: mine) }
        }
        let plain = try off.sealThumbnail(pixels, of: mine)
        #expect(plain == SealedRecord(content: pixels))
        #expect(try off.openThumbnail(plain, of: mine) == pixels)
        #expect(!off.isEncrypting && on.isEncrypting)
    }

    @Test func records_Sealed_OpenOnlyAsWhatWasSigned() throws {
        let vault = try FixedVaults(files: files).current()
        let content = Data(#"{"givenName":"Ann"}"#.utf8)
        let id = UUID()
        let sealed = try vault.sealRecord(content, .contacts, id: id, editedAt: Sample.now)
        func stored(
            _ bytes: Data, id other: UUID? = nil, at: Date = Sample.now, code: String? = nil, deleted: Date? = nil
        ) -> SyncRecord {
            SyncRecord(
                id: other ?? id, version: 1, editedAt: deleted ?? at, content: bytes, deletedAt: deleted,
                contentEditedAt: at, key: sealed.key, code: code ?? sealed.code)
        }

        #expect(try vault.openRecord(stored(sealed.content), .contacts) == content)
        // A delete has a time of its own, and leaves the time of the content.
        let later = Sample.now.addingTimeInterval(600)
        #expect(try vault.openRecord(stored(sealed.content, deleted: later), .contacts) == content)

        for (record, kind) in [
            (stored(sealed.content, at: later), SyncKind.contacts), (stored(sealed.content, id: UUID()), .contacts),
            (stored(sealed.content), .events), (stored(try forged(content)), .contacts),
            (stored(sealed.content, code: "00"), .contacts), (stored(content), .contacts),
        ] {
            #expect(throws: SanctuaryError.notFromThisKey) { _ = try vault.openRecord(record, kind) }
        }

        var deletion = stored(sealed.content, deleted: later)
        #expect(!vault.isSignedDelete(deletion, .contacts))
        deletion.deleteCode = vault.deleteCode(.contacts, id: id, editedAt: later)
        #expect(vault.isSignedDelete(deletion, .contacts) && !vault.isSignedDelete(deletion, .events))

        let off = try PlainVaults(files: files).current()
        let plain = try off.sealRecord(content, .contacts, id: id, editedAt: Sample.now)
        #expect(plain.content == content && plain.key == nil && plain.code == nil && off.deleteCode(.contacts, id: id, editedAt: later) == nil)
        #expect(off.isSignedDelete(deletion, .contacts))
        #expect(try off.openRecord(SyncRecord(id: id, version: 1, editedAt: later, content: content), .contacts) == content)
    }

    @Test func current_NothingSettledOrAnotherKey_Refuses() throws {
        let accounts = FakeAccounts(Sample.account())
        let keys = FakeKeys()
        let engine = DefaultVaultEngine(
            accounts: accounts, keys: keys, crypto: ToyCrypto(), files: files, makeSha256: { TestSha256() })
        #expect(throws: SanctuaryError.encryptionNotSetUp) { _ = try engine.current() }

        try keys.save(.off, for: Sample.server)
        #expect(try !engine.current().isEncrypting)

        let identity = AgeIdentity.random()
        let publicKey = try identity.recipient(ToyCrypto()).text
        try keys.save(.on(publicKey: publicKey), for: Sample.server)
        #expect(throws: SanctuaryError.encryptionNotSetUp) { _ = try engine.current() }
        try keys.save(identity: AgeIdentity.random().text, for: publicKey)
        #expect(throws: SanctuaryError.encryptionNotSetUp) { _ = try engine.current() }
        try keys.save(identity: identity.text, for: publicKey)
        #expect(try engine.current().isEncrypting)

        accounts.delete()
        #expect(throws: SanctuaryError.signInExpired) { _ = try engine.current() }
    }
}

private final class FakeAccountKeys: AccountKeyAccessor {
    let answer = Shared<Result<ServerKey, SanctuaryError>>(.success(.none))

    func publicKey(on server: URL, accessToken: String) async throws -> ServerKey { try answer.value.get() }
    func setPublicKey(_ publicKey: String, on server: URL, accessToken: String) async throws {
        if case .key(let old) = try answer.value.get(), old != publicKey {
            throw SanctuaryError.encryptionNotPossible
        }
        answer.value = .success(.key(publicKey))
    }
}

@Suite struct EncryptionManagerTests {
    private let server = FakeAccountKeys()
    private let files = FakeRemoteFiles()
    private let keys = FakeKeys()

    private var manager: DefaultEncryptionManager {
        DefaultEncryptionManager(
            accessTokens: FakeAccess(), accountKeys: server, remoteFiles: files,
            accounts: FakeAccounts(Sample.account()), keys: keys, crypto: ToyCrypto(),
            backups: DefaultKeyBackupEngine(crypto: ToyCrypto(), workFactor: 4))
    }

    private var choice: EncryptionChoice? { keys.choices.value[Sample.server] }

    /// As turning encryption on leaves things, on an account with nothing in it.
    private func turnOn(_ key: NewKey) throws {
        try keys.save(identity: key.identity, for: key.publicKey)
        try keys.save(.on(publicKey: key.publicKey), for: Sample.server)
        server.answer.value = .success(.key(key.publicKey))
    }

    private func manager(signedInAs user: String) -> DefaultEncryptionManager {
        var tokens = Sample.account().tokens
        tokens = Tokens(
            accessToken: tokens.accessToken, refreshToken: tokens.refreshToken, expiresAt: tokens.expiresAt,
            identity: user)
        return DefaultEncryptionManager(
            accessTokens: FakeAccess(), accountKeys: server, remoteFiles: files,
            accounts: FakeAccounts(Account(connection: Sample.connection, tokens: tokens)), keys: keys,
            crypto: ToyCrypto(), backups: DefaultKeyBackupEngine(crypto: ToyCrypto(), workFactor: 4))
    }

    @Test func keptKey_IsOfferedOnlyToTheUserWhoHadIt() async throws {
        let key = try manager.newKey()
        try turnOn(key)
        _ = try await manager(signedInAs: "ann").status()
        // Signed out, and the server set up anew.
        try keys.forget(Sample.server)
        server.answer.value = .success(.none)
        files.pages.value = [RemoteFilePage(files: [], next: nil)]

        #expect(try await manager(signedInAs: "ann").status() == .undecided)
        #expect(try manager(signedInAs: "ann").keptKey() == key.identity)
        #expect(try manager(signedInAs: "bob").keptKey() == nil)
        #expect(try manager.keptKey() == nil)
        #expect(choice == nil)

        try keys.removeIdentity(for: key.publicKey)
        #expect(try manager(signedInAs: "ann").keptKey() == nil)
    }

    @Test func status_NewAccount_IsUndecided() async throws {
        files.pages.value = [RemoteFilePage(files: [], next: nil)]
        #expect(try await manager.status() == .undecided)
        #expect(choice == nil)
    }

    @Test func status_AccountWithFilesOrAnOldServer_IsOff() async throws {
        files.pages.value = [RemoteFilePage(files: [Sample.remoteFile()], next: nil)]
        #expect(try await manager.status() == .off)
        #expect(choice == .off)

        try keys.forget(Sample.server)
        server.answer.value = .success(.unsupported)
        #expect(try await manager.status() == .off)
    }

    @Test func removeKey_TakesItOffThisDevice_AndItsBackupBringsItBack() async throws {
        let key = try manager.newKey()
        try turnOn(key)
        let backup = try await manager.backup(of: key.identity, password: "open sesame")

        try manager.removeKey()

        #expect(try manager.privateKey() == nil)
        #expect(try await manager.status() == .needsKey)
        let found = try await manager.key(inBackup: Data(backup.utf8), password: "open sesame")
        #expect(try await manager.importKey(found) == .on(publicKey: key.publicKey))
    }

    @Test func status_ServerHasAKeyThisDeviceLacks_NeedsIt_AndOnlyTheRightOneIsTaken() async throws {
        let key = try manager.newKey()
        server.answer.value = .success(.key(key.publicKey))
        #expect(try await manager.status() == .needsKey)
        #expect(try manager.privateKey() == nil)

        await #expect(throws: SanctuaryError.wrongKey) { try await manager.importKey(manager.newKey().identity) }
        await #expect(throws: SanctuaryError.invalidKey) { try await manager.importKey("hello") }
        #expect(choice == nil)
        #expect(try await manager.importKey(key.identity) == .on(publicKey: key.publicKey))
    }

    @Test func status_KeyNeeded_LeavesNothingThatWouldSendInTheClear() async throws {
        try await manager.turnOff()
        server.answer.value = .success(.key(try manager.newKey().publicKey))
        #expect(try await manager.status() == .needsKey)
        #expect(choice == nil)
    }

    @Test func status_ServerSetUpAnewAndEmpty_TakesTheSameKeyAgain() async throws {
        let key = try manager.newKey()
        try turnOn(key)
        server.answer.value = .success(.none)
        files.pages.value = [RemoteFilePage(files: [], next: nil)]
        #expect(try await manager.status() == .on(publicKey: key.publicKey))
        #expect(server.answer.value == .success(.key(key.publicKey)))
    }

    @Test func status_ServerNoLongerHasTheKey_SendsNothing() async throws {
        let key = try manager.newKey()
        try turnOn(key)
        files.pages.value = Array(repeating: RemoteFilePage(files: [Sample.remoteFile()], next: nil), count: 2)
        for answer in [ServerKey.none, .unsupported] {
            server.answer.value = .success(answer)
            await #expect(throws: SanctuaryError.encryptionKeyMissingOnServer) { try await manager.status() }
        }
    }

    @Test func status_ServerOutOfReach_IsNotSettled_ThoughWhatWasIsRemembered() async throws {
        server.answer.value = .failure(.unreachable)
        #expect(manager.remembered() == nil)

        try await manager.turnOff()
        await #expect(throws: SanctuaryError.unreachable) { try await manager.status() }
        #expect(manager.remembered() == .off)

        try keys.save(.on(publicKey: "age1gone"), for: Sample.server)
        #expect(manager.remembered() == .needsKey)
    }
}

@Suite struct EncryptedBackupTests {
    private func world() -> PhotoWorld {
        var world = PhotoWorld()
        world.encrypts = true
        return world
    }

    @Test func backup_Twice_SendsEachOriginalOnceAndOnlyEncrypted() async throws {
        let world = world()
        world.photos.take("a", at: 100)

        let (_, first) = try await world.run()
        let (_, second) = try await world.run()

        #expect(first.backedUp == 1 && second.backedUp == 1)
        let stored = world.server.stored.value
        #expect(stored.count == 1)
        #expect(stored[0].content.starts(with: Data("age-encryption.org/v1".utf8)))
        #expect(stored[0].content.range(of: Data("a photo".utf8)) == nil)
        #expect(stored[0].file.contentTag != nil)
        #expect(world.temporaryFiles.allSatisfy { !$0.hasSuffix("content") && !$0.contains(".") })
    }

    @Test func restoreRemoveAndPictures_WorkOnEncryptedItems() async throws {
        let world = world()
        world.server.keepsThumbnails.value = true
        world.photos.take("a", at: 100, live: true)
        _ = try await world.run()

        // Pictures are stored encrypted, and recognised items are the ones on the server.
        #expect(world.server.pictures.value.values.allSatisfy { $0.content.starts(with: Data("age-".utf8)) })
        let items = BackedUpItem.grouping(world.server.stored.value.map(\.file))
        #expect(try await world.device.presence(of: items).onDevice[items[0].id] == "a")
        let plan = try await world.device.planRemoval(of: items)
        #expect(plan.candidates.count == 1 && plan.notBackedUp == 0)
        #expect(try await world.device.remove(plan) == 1)

        let restored = try await world.restores.restore(items) { _ in }
        #expect(restored.restored == 1 && restored.failed == 0)
        #expect(world.photos.contents.value["restored 1 photo"] == Data("a photo".utf8))
        // Restored originals are known without being read, and nothing is sent again.
        let again = try await world.restores.restore(items) { _ in }
        #expect(again.alreadyOnDevice == 1)
        _ = try await world.run()
        #expect(world.server.stored.value.count == 2)
        #expect(world.temporaryFiles.allSatisfy { !$0.contains(".") })
    }

    @Test func picking_EncryptedContentAlreadyThere_IsFoundAndDownloadsAsTheOriginal() async throws {
        let world = world()
        world.photos.take("a", at: 100)
        let picked = try await world.picking.originals(ofItem: "a")
        _ = try await world.picking.upload(picked[0]) { _ in }

        let again = try await world.picking.originals(ofItem: "a")
        let existing = try #require(try await world.picking.existing(again[0]))
        let copy = try await world.picking.download(existing)
        #expect(try Data(contentsOf: copy) == Data("a photo".utf8))
    }
}

extension RemoteFile {
    func with(key: String?, info: Data?) -> RemoteFile {
        var file = self
        file.key = key
        file.info = info
        return file
    }
}
