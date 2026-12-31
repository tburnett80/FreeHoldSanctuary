import Foundation
import Testing

@testable import SanctuaryCore

private func contact(_ given: String, _ family: String = "Test", phone: String = "", email: String = "") -> Data {
    var card = ContactCard()
    card.givenName = given
    card.familyName = family
    if !phone.isEmpty { card.phones = [.init(label: "mobile", value: phone)] }
    if !email.isEmpty { card.emails = [.init(label: "home", value: email)] }
    return try! RecordCoding.encode(card)
}

private final class FakeStore: RecordStoreAccessor {
    let granted = Shared(RecordAccess.full)
    let items = Shared<[String: Data]>([:])
    /// Still there although not listed.
    let unlisted = Shared<Set<String>>([])
    let unwritable = Shared(false)
    private let next = Shared(0)
    /// The accounts on the device, and which one a record is in.
    let accounts = Shared<Set<String>>(["icloud"])
    let account = Shared<[String: String]>([:])

    func sources() async -> Set<String> { accounts.value }
    private func local(_ id: String, _ content: Data) -> LocalRecord {
        LocalRecord(id: id, content: content, source: account.value[id] ?? "icloud")
    }

    func access() -> RecordAccess { granted.value }
    func requestAccess() async -> RecordAccess { granted.value }
    func records() async throws -> [LocalRecord] {
        items.value.filter { !unlisted.value.contains($0.key) }.map { local($0.key, $0.value) }
    }
    func record(_ id: String) async -> LocalRecord? { items.value[id].map { local(id, $0) } }
    func add(_ content: Data) async throws -> LocalRecord {
        if unwritable.value { throw SanctuaryError.recordUnavailable }
        next.change { $0 += 1 }
        let id = "added \(next.value)"
        items.change { $0[id] = content }
        return local(id, content)
    }
    func update(_ id: String, to content: Data) async throws -> LocalRecord {
        if unwritable.value { throw SanctuaryError.deviceStorage }
        items.change { $0[id] = content }
        return local(id, content)
    }
    func remove(_ id: String) async throws { items.change { $0[id] = nil } }
}

/// Behaves as the server's sync API does: the last to arrive wins, and a version it was not built on is kept.
private final class FakeRecordServer: RemoteRecordAccessor {
    let records = Shared<[UUID: SyncRecord]>([:])
    let kept = Shared<[ReplacedRecord]>([])
    let writes = Shared(0)
    /// Whether every record written came with the hash of its content.
    let sentHashes = Shared(true)
    let asked = Shared<[Bool]>([])
    private let version = Shared<Int64>(0)
    let list = Shared("list-1")

    struct Backup {
        let records: [UUID: SyncRecord]
        let version: Int64
    }

    func backUp() -> Backup { Backup(records: records.value, version: version.value) }

    /// As after the admin restores a backup and gives the lists new IDs, or with nothing, after losing the database.
    func restore(_ backup: Backup = Backup(records: [:], version: 0), newList: Bool = true) {
        records.value = backup.records
        version.value = backup.version
        if newList { list.value += "+" }
    }
    /// Small, so that more than one page is asked for.
    let pageSize = 2

    func changes(
        _ kind: SyncKind, list known: String?, after: Int64, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> RecordChanges {
        asked.value.append(unmeteredOnly)
        let highest = records.value.values.map(\.version).max() ?? 0
        if known.map({ $0 != list.value }) ?? (after > 0) || after > highest {
            throw SanctuaryError.listReset
        }
        let changed = records.value.values.filter { $0.version > after }.sorted { $0.version < $1.version }
        let page = Array(changed.prefix(pageSize))
        return RecordChanges(list: list.value, records: page, next: page.last?.version ?? after, more: changed.count > pageSize)
    }

    func put(
        _ kind: SyncKind, id: UUID, record: SealedRecord, editedAt: Date, baseVersion: Int64?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord {
        var hash = TestSha256()
        hash.update(record.content)
        if record.sha256 != hash.digest().hex { sentHashes.value = false }
        return write(
            SyncRecord(
                id: id, version: 0, editedAt: editedAt, content: record.content, key: record.key, code: record.code),
            builtOn: baseVersion)
    }

    func delete(
        _ kind: SyncKind, id: UUID, editedAt: Date, baseVersion: Int64?, key: String?, code: String?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord {
        guard let old = records.value[id] else { throw SanctuaryError.fileNotFound }
        return write(
            SyncRecord(
                id: id, version: 0, editedAt: editedAt, content: old.content, deletedAt: editedAt,
                contentEditedAt: old.contentEditedAt, key: old.key, code: old.code, deleteCode: code),
            builtOn: baseVersion)
    }

    func replaced(
        _ kind: SyncKind, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> [ReplacedRecord] { kept.value }

    func eraseRecord(_ kind: SyncKind, id: UUID, on server: URL, accessToken: String) async throws {
        records.change { $0[id] = nil }
    }

    func eraseReplaced(_ kind: SyncKind, entryId: UUID, on server: URL, accessToken: String) async throws {
        kept.change { $0.removeAll { $0.entryId == entryId } }
    }

    @discardableResult
    func write(_ record: SyncRecord, builtOn base: Int64?) -> SyncRecord {
        if let old = records.value[record.id], old.version != base, old.deletedAt == nil {
            kept.change { $0.append(ReplacedRecord(entryId: UUID(), record: old, replacedAt: record.editedAt)) }
        }
        writes.change { $0 += 1 }
        version.change { $0 += 1 }
        let stored = SyncRecord(
            id: record.id, version: version.value, editedAt: record.editedAt, content: record.content,
            deletedAt: record.deletedAt, contentEditedAt: record.contentEditedAt, key: record.key, code: record.code,
            deleteCode: record.deleteCode)
        records.change { $0[record.id] = stored }
        return stored
    }

    /// As a server that lost or damaged what it stored: the same record and version with other content.
    func damage(_ id: UUID, content: Data, missing: Bool = false) {
        records.change {
            guard let old = $0[id] else { return }
            var expected = TestSha256()
            expected.update(old.content)
            $0[id] = SyncRecord(
                id: id, version: old.version, editedAt: old.editedAt, content: content, deletedAt: old.deletedAt,
                contentEditedAt: old.contentEditedAt, key: old.key, code: old.code, deleteCode: old.deleteCode,
                contentSha256: expected.digest().hex, contentMissing: missing)
        }
    }

    /// As another device would, or a server that cannot make codes when `vault` is nil.
    func elsewhere(_ id: UUID, _ content: Data?, at time: Date = Sample.now, vault: Vault? = nil) {
        let old = records.value[id]
        if let content {
            let sealed = try? vault?.sealRecord(content, .contacts, id: id, editedAt: time)
            write(
                SyncRecord(
                    id: id, version: 0, editedAt: time, content: sealed?.content ?? content, key: sealed?.key,
                    code: sealed?.code),
                builtOn: old?.version)
        } else {
            write(
                SyncRecord(
                    id: id, version: 0, editedAt: time, content: old!.content, deletedAt: time,
                    contentEditedAt: old!.contentEditedAt, key: old!.key, code: old!.code,
                    deleteCode: vault?.deleteCode(.contacts, id: id, editedAt: time)),
                builtOn: old?.version)
        }
    }

    var live: [Data] { records.value.values.filter { $0.deletedAt == nil }.map(\.content) }
}

private struct Device {
    let store = FakeStore()
    let folder = TemporaryFolder()
    let server: FakeRecordServer
    var encrypts = false

    var states: DiskSyncStateAccessor { DiskSyncStateAccessor(folder: folder.url) }
    var rule: any NetworkRuleEngine = FakeRule()

    var manager: DefaultSyncManager {
        let files = DiskLocalFileAccessor(root: folder.url)
        return DefaultSyncManager(
            engine: ContactRecordEngine(), store: store, remote: server, states: states, accessTokens: FakeAccess(),
            vaults: encrypts ? FixedVaults(files: files) as any VaultEngine : PlainVaults(files: files),
            rule: rule, makeSha256: { TestSha256() }, now: { Sample.now.addingTimeInterval(60) })
    }

    func start() async throws {
        _ = try await manager.turnOn(merging: [])
    }

    @discardableResult
    func sync(_ many: Bool = false) async throws -> SyncResult {
        try await manager.sync(allowingManyDeletes: many)
    }

    var contacts: [Data] { Array(store.items.value.values) }
}

@Suite struct SyncManagerTests {
    @Test func wifiOnly_HoldsSyncBackOnMobileData_AndKeepsRequestsOffIt() async throws {
        let server = FakeRecordServer()
        var device = Device(server: server)
        let rule = FakeRule()
        rule.unmetered.value = true
        device.rule = rule
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        #expect(!server.asked.value.isEmpty && server.asked.value.allSatisfy { $0 })

        rule.held.value = true
        await #expect(throws: SanctuaryError.wifiRequired) { try await device.sync() }
        await #expect(throws: SanctuaryError.wifiRequired) { _ = try await device.manager.deleted() }
    }

    private let server = FakeRecordServer()

    @Test func changesAndDeletes_OnOneDevice_AppearOnTheOther() async throws {
        for encrypts in [false, true] {
            let server = FakeRecordServer()
            var first = Device(server: server), second = Device(server: server)
            first.encrypts = encrypts
            second.encrypts = encrypts
            first.store.items.value = ["a": contact("Ann"), "b": contact("Bob"), "c": contact("Cat")]
            try await first.start()
            try await second.start()
            #expect(Set(second.contacts) == Set(first.contacts))
            #expect(server.live.allSatisfy { $0.starts(with: Data("age-".utf8)) == encrypts })
            #expect(server.sentHashes.value == true)

            first.store.items.change { $0["a"] = contact("Anne") }
            first.store.items.change { $0["b"] = nil }
            #expect(try await first.sync().sent == 2)
            #expect(try await second.sync().received == 2)
            #expect(Set(second.contacts) == [contact("Anne"), contact("Cat")])

            // Nothing left to say in either direction.
            let writes = server.writes.value
            #expect(try await first.sync() == SyncResult())
            #expect(try await second.sync() == SyncResult())
            #expect(server.writes.value == writes)
        }
    }

    @Test func recordArrivingDamaged_IsNotSavedAndIsAskedForAgain() async throws {
        var first = Device(server: server), second = Device(server: server)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        try await second.start()
        first.store.items.value = ["a": contact("Anne")]
        try await first.sync()
        let good = server.records.value.values.first!
        var hash = TestSha256()
        hash.update(good.content)
        var damaged = good
        damaged.contentSha256 = hash.digest().hex
        damaged.content = contact("Anx")
        server.records.change { $0[good.id] = damaged }
        first.encrypts = false

        let result = try await second.sync()

        #expect(result.failed == 1 && result.refused == 0 && second.contacts == [contact("Ann")])
        var whole = damaged
        whole.content = good.content
        server.records.change { $0[good.id] = whole }
        #expect(try await second.sync().received == 1)
        #expect(second.contacts == [contact("Anne")])
    }

    @Test func recordsTheServerMadeUp_AreLeftAloneAndReported() async throws {
        var device = Device(server: server)
        device.encrypts = true
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        let id = server.records.value.keys.first!

        // Encrypted to the right key, as the server can, but not signed with it.
        let identity = AgeIdentity(secret: Data(repeating: 7, count: 32))
        var encryptor = try AgeEncryptor(recipient: identity.recipient(ToyCrypto()), crypto: ToyCrypto())
        var forged = Data()
        try encryptor.update(contact("Mallory")) { forged.append($0) }
        try encryptor.finish { forged.append($0) }
        server.elsewhere(id, forged, at: Sample.now.addingTimeInterval(120))
        server.elsewhere(UUID(), forged)

        let result = try await device.sync()
        #expect(result.failed == 2 && result.refused == 2 && result.received == 0)
        #expect(device.contacts == [contact("Ann")])
        // Said again until it is put right.
        #expect(try await device.sync().refused == 2)

        var second = Device(server: server)
        second.encrypts = true
        #expect(try await second.manager.preview().refused == 2)
    }

    @Test func changedOnBoth_TheOneSeenLastWins_AndTheOtherGoesToRecentlyDeleted() async throws {
        let device = Device(server: server)
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        let id = server.records.value.keys.first!

        server.elsewhere(id, contact("Server"))
        device.store.items.change { $0["a"] = contact("Device") }
        try await device.sync()
        #expect(device.contacts == [contact("Device")] && server.live == [contact("Device")])
        let deleted = try await device.manager.deleted()
        #expect(deleted.map(\.summary.title) == ["Server Test"] && deleted[0].replacedRecord == id)

        // Brought back, it takes the place of the current one, which is kept in turn.
        try await device.manager.restore(deleted[0])
        try await device.sync()
        #expect(device.contacts == [contact("Server")] && server.live == [contact("Server")])
        #expect(try await device.manager.deleted().contains { $0.summary.title == "Device Test" })

        let gone = DeletedRecord(
            id: UUID(), summary: .init(title: "", detail: ""), deletedAt: Sample.now, replacedRecord: id)
        await #expect(throws: SanctuaryError.fileNotFound) { try await device.manager.restore(gone) }
    }

    @Test func unsignedDeletesAndOlderVersions_AreIgnored() async throws {
        var device = Device(server: server)
        device.encrypts = true
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        let id = server.records.value.keys.first!
        let vault = try FixedVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()

        server.elsewhere(id, nil, at: Sample.now.addingTimeInterval(120))
        #expect(try await device.sync().refused == 1)
        #expect(device.contacts == [contact("Ann")])

        // Signed once, but older than what this device has.
        server.elsewhere(id, contact("Old"), at: Sample.now.addingTimeInterval(-3_600), vault: vault)
        #expect(try await device.sync().refused == 1)
        #expect(device.contacts == [contact("Ann")])

        server.elsewhere(id, contact("Newer"), at: Sample.now.addingTimeInterval(180), vault: vault)
        #expect(try await device.sync().received == 1)
        server.elsewhere(id, nil, at: Sample.now.addingTimeInterval(240), vault: vault)
        #expect(try await device.sync().received == 1 && device.contacts.isEmpty)
    }

    @Test func changedOnOneAndDeletedOnTheOther_IsKept() async throws {
        let device = Device(server: server)
        device.store.items.value = ["a": contact("Ann"), "b": contact("Bob")]
        try await device.start()
        let ids = Dictionary(uniqueKeysWithValues: server.records.value.map { ($0.value.content, $0.key) })

        device.store.items.change { $0["a"] = nil }
        server.elsewhere(ids[contact("Ann")]!, contact("Anne"))
        server.elsewhere(ids[contact("Bob")]!, nil)
        device.store.items.change { $0["b"] = contact("Bobby") }
        try await device.sync()

        #expect(Set(device.contacts) == [contact("Anne"), contact("Bobby")])
        #expect(Set(server.live) == [contact("Anne"), contact("Bobby")])
    }

    @Test func manyDeletes_WaitForTheUser() async throws {
        let device = Device(server: server)
        for number in 0..<8 {
            device.store.items.change { $0["\(number)"] = contact("Number \(number)") }
        }
        try await device.start()
        device.store.items.value = [:]

        #expect(try await device.sync().heldDeletes == 8)
        #expect(server.live.count == 8 && device.contacts.isEmpty)
        #expect(try await device.sync(true).sent == 8)
        #expect(server.live.isEmpty)
    }

    @Test func accountRemovedFromTheDevice_ItsDeletesWaitForTheUser() async throws {
        let device = Device(server: server)
        device.store.accounts.value = ["icloud", "work"]
        device.store.account.value = ["b": "work"]
        device.store.items.value = ["a": contact("Ann"), "b": contact("Bob")]
        try await device.start()

        device.store.accounts.value = ["icloud"]
        device.store.items.change { $0["b"] = nil }
        #expect(try await device.sync().heldDeletes == 1)
        #expect(server.live.count == 2)
        #expect(try await device.sync(true).sent == 1)
        #expect(server.live == [contact("Ann")])
    }

    @Test func recordNotListedButThere_IsNotTakenForDeleted() async throws {
        let device = Device(server: server)
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        device.store.unlisted.value = ["a"]
        server.elsewhere(server.records.value.keys.first!, contact("Anne"))

        try await device.sync()
        // What changed elsewhere reaches it all the same.
        #expect(server.live == [contact("Anne")] && device.contacts == [contact("Anne")])

        server.elsewhere(server.records.value.keys.first!, nil)
        try await device.sync()
        #expect(device.contacts.isEmpty)
        #expect(try await device.sync() == SyncResult() && server.live.isEmpty)
    }

    @Test func deleted_Restored_ComesBack() async throws {
        let device = Device(server: server)
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        device.store.items.value = [:]
        try await device.sync()

        let deleted = try await device.manager.deleted()
        #expect(deleted.map(\.summary.title) == ["Ann Test"])
        try await device.manager.restore(deleted[0])
        try await device.sync()
        #expect(device.contacts == [contact("Ann")])
        #expect(try await device.manager.deleted().isEmpty)

        let unknown = DeletedRecord(id: UUID(), summary: .init(title: "", detail: ""), deletedAt: Sample.now)
        await #expect(throws: SanctuaryError.fileNotFound) { try await device.manager.restore(unknown) }
    }

    @Test func firstSync_MergesIdenticalAndAsksAboutNearOnes() async throws {
        let other = Device(server: server)
        other.store.items.value = [
            "1": contact("Same", phone: "+1 (555) 010-0001"), "2": contact("Near", email: "n@x.test"),
            "3": contact("Server", "Only"),
        ]
        try await other.start()

        let device = Device(server: server)
        device.store.items.value = [
            "a": contact("Same", phone: "15550100001"), "b": contact("Near", phone: "5550100002"),
            "c": contact("Device", "Only"),
        ]
        let preview = try await device.manager.preview()
        #expect(preview.identical == 1 && preview.toDevice == 1 && preview.toServer == 1)
        #expect(preview.nearMatches.map(\.local.title) == ["Near Test"])
        #expect(try !device.manager.isOn() && device.contacts.count == 3)

        _ = try await device.manager.turnOn(merging: preview.nearMatches)

        #expect(device.contacts.count == 4 && server.live.count == 4)
        let merged = try RecordCoding.decode(ContactCard.self, from: device.store.items.value["b"]!)
        #expect(merged.phones.count == 1 && merged.emails.map(\.value) == ["n@x.test"])
        try await other.sync()
        #expect(other.contacts.count == 4)
    }

    @Test func turnedOff_DoesNothing_AndWithoutFullAccessNothingIsDeleted() async throws {
        let device = Device(server: server)
        device.store.items.value = ["a": contact("Ann")]
        #expect(try await device.sync() == SyncResult())
        try await device.start()

        device.store.granted.value = .limited
        device.store.items.value = [:]
        await #expect(throws: SanctuaryError.recordsAccessDenied) { try await device.sync() }
        #expect(server.live.count == 1)

        try device.manager.turnOff()
        #expect(try !device.manager.isOn())
    }

    @Test func recordThatCannotBeSaved_IsAskedForAgain() async throws {
        let device = Device(server: server)
        try await device.start()
        server.elsewhere(UUID(), contact("Ann"))
        device.store.unwritable.value = true
        #expect(try await device.sync().failed == 1)
        device.store.unwritable.value = false
        #expect(try await device.sync().received == 1)
    }
}

@Suite struct RecordEngineTests {
    @Test func contacts_AreMatchedByWhatTheyMean() {
        let engine = ContactRecordEngine()
        let one = contact("Ann", phone: "555-010-0001")
        #expect(engine.match(one, contact("Ann", phone: "(555) 0100001")) == .identical)
        #expect(engine.match(one, contact("ann")) == .near)
        #expect(engine.match(one, contact("Zed", phone: "5550100001")) == .near)
        #expect(engine.match(one, contact("Zed")) == .different)
        #expect(engine.match(one, Data()) == .different)
        #expect(engine.summary(one).title == "Ann Test" && engine.summary(one).detail == "555-010-0001")
        #expect(engine.summary(Data()).title == "Contact")
        #expect(engine.summary(contact("", "")).title == "No name")
        #expect(engine.merge(Data(), one) == one)
    }

    @Test func events_AreMatchedByTitleAndStart() throws {
        let engine = EventRecordEngine()
        var event = EventEntry(title: "Dentist", start: Sample.now, end: Sample.now.addingTimeInterval(3_600))
        let plain = try RecordCoding.encode(event)
        event.location = "Town"
        event.notes = "Bring card"
        event.url = "https://x.test"
        event.repeats = .init(frequency: .weekly, weekdays: [2])
        let full = try RecordCoding.encode(event)

        #expect(engine.match(plain, plain) == .identical)
        #expect(engine.match(plain, full) == .near)
        #expect(engine.match(plain, Data()) == .different)
        #expect(engine.merge(full, plain) == full)
        #expect(engine.merge(Data(), plain) == plain)
        #expect(engine.summary(full).title == "Dentist" && !engine.summary(full).detail.isEmpty)
        #expect(engine.summary(Data()).title == "Event")
    }
}

/// What happens when the server has lost changes, with and without encryption.
@Suite struct SyncAfterServerResetTests {
    private let server = FakeRecordServer()

    private func device(_ encrypts: Bool) -> Device {
        var device = Device(server: server)
        device.encrypts = encrypts
        return device
    }

    private func opened(_ device: Device) throws -> Set<Data> {
        let vault = try device.encrypts
            ? FixedVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
            : PlainVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
        return Set(try server.records.value.values.filter { $0.deletedAt == nil }.map {
            try vault.openRecord($0, .contacts)
        })
    }

    @Test(arguments: [false, true])
    func emptiedServer_GetsEverythingAgainUnderTheSameIDs(encrypts: Bool) async throws {
        let first = device(encrypts), second = device(encrypts)
        first.store.items.value = ["a": contact("Ann"), "b": contact("Bob")]
        try await first.start()
        try await second.start()
        let ids = Set(server.records.value.keys)
        server.restore()

        #expect(try await first.sync().sent == 2)
        #expect(try await second.sync().sent == 0)

        #expect(Set(server.records.value.keys) == ids)
        #expect(Set(first.contacts) == [contact("Ann"), contact("Bob")] && Set(second.contacts) == Set(first.contacts))
        #expect(try opened(first) == Set(first.contacts))
        #expect(try await first.sync() == SyncResult())
    }

    @Test(arguments: [(false, true), (true, true), (false, false), (true, false)])
    func olderBackup_NeverRemovesOrTurnsBackAnythingHere(encrypts: Bool, newList: Bool) async throws {
        let first = device(encrypts)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        let backup = server.backUp()
        first.store.items.change {
            $0["a"] = contact("Anne")
            $0["b"] = contact("Bob")
            $0["c"] = contact("Cat")
        }
        try await first.sync()
        // The position passes this device's own changes at the next look. Until then only a new list tells of a restore.
        try await first.sync()
        let ids = Set(server.records.value.keys)
        server.restore(backup, newList: newList)

        let result = try await first.sync()

        #expect(result.sent == 3 && result.received == 0)
        #expect(Set(first.contacts) == [contact("Anne"), contact("Bob"), contact("Cat")])
        #expect(Set(server.records.value.keys) == ids)
        #expect(try opened(first) == Set(first.contacts))
    }

    @Test(arguments: [false, true])
    func restoredDeleteOlderThanThisRecord_DoesNotRemoveIt(encrypts: Bool) async throws {
        let first = device(encrypts)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        let id = try #require(server.records.value.keys.first)
        let vault = try encrypts
            ? FixedVaults(files: DiskLocalFileAccessor(root: first.folder.url)).current()
            : PlainVaults(files: DiskLocalFileAccessor(root: first.folder.url)).current()
        server.elsewhere(id, nil, at: Sample.now, vault: vault)
        server.list.value += "+"

        _ = try await first.sync()

        #expect(first.contacts == [contact("Ann")])
        #expect(try opened(first) == [contact("Ann")])
    }

    @Test func deleteLaterThanThisRecord_StaysOnTheServerAndTheRecordStaysHere() async throws {
        let first = device(false)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        server.elsewhere(try #require(server.records.value.keys.first), nil, at: Sample.now.addingTimeInterval(600))
        server.list.value += "+"

        #expect(try await first.sync() == SyncResult())

        #expect(first.contacts == [contact("Ann")] && server.live.isEmpty)
    }

    /// As kept by a build from before lists, also after sync was off and the position went back to the start.
    @Test(arguments: [Int64(0), 40])
    func keptWithoutAList_AgainstAnEmptiedServer_SendsEverything(cursor: Int64) async throws {
        let first = device(false)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        var state = try first.states.load(.contacts)
        state.list = nil
        state.cursor = cursor
        try first.states.save(state, .contacts)
        server.restore(newList: false)

        #expect(try await first.sync().sent == 1)
        #expect(server.live == [contact("Ann")])
    }

    @Test func deletedHere_AndNotOnTheServer_IsJustForgotten() async throws {
        let first = device(false)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        first.store.items.value = [:]
        server.restore()

        #expect(try await first.sync() == SyncResult())
        #expect(try first.states.load(.contacts).links.isEmpty)
    }

    @Test func checkCutShort_IsMadeAgain() async throws {
        let first = device(false), second = device(false)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        try await second.start()
        // A later change elsewhere, which this device has to write down.
        server.elsewhere(try #require(server.records.value.keys.first), contact("Anne"), at: Sample.now.addingTimeInterval(600))
        server.list.value += "+"
        second.store.unwritable.value = true
        await #expect(throws: SanctuaryError.deviceStorage) { try await second.sync() }
        #expect(try second.states.load(.contacts).list == nil)

        second.store.unwritable.value = false
        #expect(try await second.sync().received == 1)
        #expect(second.contacts == [contact("Anne")])
        #expect(try second.states.load(.contacts).list == server.list.value)
    }

    @Test func preview_AfterAReset_CountsWhatWouldBeSentAgain() async throws {
        let first = device(false)
        first.store.items.value = ["a": contact("Ann")]
        try await first.start()
        try first.manager.turnOff()
        server.restore()

        #expect(try await first.manager.preview().toServer == 1)
    }
}

/// A record whose content the server has lost or damaged never changes or removes anything here.
@Suite struct SyncMissingContentTests {
    private let server = FakeRecordServer()

    private func paired(_ encrypts: Bool) async throws -> (Device, UUID) {
        var device = Device(server: server)
        device.encrypts = encrypts
        device.store.items.value = ["a": contact("Ann")]
        try await device.start()
        // The position passes this device's own record.
        try await device.sync()
        return (device, try #require(server.records.value.keys.first))
    }

    @Test(arguments: [false, true])
    func missingContent_LeavesThisDeviceAloneAndGetsTheCopyBack(encrypts: Bool) async throws {
        let (device, id) = try await paired(encrypts)
        server.damage(id, content: Data(), missing: true)
        // As after a restore, which has the whole list read again.
        server.list.value += "+"

        let result = try await device.sync()

        #expect(result.sent == 1 && result.received == 0 && result.failed == 0)
        #expect(device.contacts == [contact("Ann")])
        #expect(server.records.value[id]?.content.isEmpty == false)
        #expect(try await device.sync() == SyncResult())
    }

    @Test(arguments: [false, true])
    func emptyRecordNewToThisDevice_IsIgnored(encrypts: Bool) async throws {
        let (first, id) = try await paired(encrypts)
        var second = Device(server: server)
        second.encrypts = first.encrypts
        server.damage(id, content: Data(), missing: true)

        try await second.start()

        #expect(second.contacts.isEmpty && server.records.value[id]?.content.isEmpty == true)
    }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func deletedRecordWithoutGoodContent_RemovesNothing(encrypts: Bool, damaged: Bool) async throws {
        let (device, id) = try await paired(encrypts)
        let vault = try encrypts
            ? FixedVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
            : PlainVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
        server.elsewhere(id, nil, at: Sample.now.addingTimeInterval(600), vault: vault)
        server.damage(id, content: damaged ? Data("junk".utf8) : Data(), missing: !damaged)

        try await device.sync()
        server.list.value += "+"
        try await device.sync()

        #expect(device.contacts == [contact("Ann")])
    }

    @Test(arguments: [false, true])
    func erasedDelete_IsStillCarriedOut(encrypts: Bool) async throws {
        let (device, id) = try await paired(encrypts)
        let vault = try encrypts
            ? FixedVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
            : PlainVaults(files: DiskLocalFileAccessor(root: device.folder.url)).current()
        server.elsewhere(id, nil, at: Sample.now.addingTimeInterval(600), vault: vault)
        server.damage(id, content: Data())

        try await device.sync()

        #expect(device.contacts.isEmpty)
    }
}
