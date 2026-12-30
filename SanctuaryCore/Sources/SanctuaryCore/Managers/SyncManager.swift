import Foundation

/// Keeps one kind of record the same on this device and the server.
public protocol SyncManager: Sendable {
    func isOn() throws -> Bool
    func turnOff() throws
    /// What turning sync on would do. Asks for access, and changes nothing.
    func preview() async throws -> SyncPreview
    /// Turns sync on. `merging` names the near matches the user says are the same record.
    func turnOn(merging: [SyncPreview.NearMatch]) async throws -> SyncResult
    /// Passes changes both ways. Many deletes on this device wait for `allowingManyDeletes`.
    func sync(allowingManyDeletes: Bool) async throws -> SyncResult
    /// Deleted records that can still be brought back, the last deleted first.
    func deleted() async throws -> [DeletedRecord]
    /// Brings one back to the server. The next sync brings it to the device.
    func restore(_ record: DeletedRecord) async throws
}

public struct DefaultSyncManager: SyncManager {
    /// More deletes than this, and more than half of everything, look like an accident.
    static let manyDeletes = 5

    private let engine: any RecordEngine
    private let store: any RecordStoreAccessor
    private let remote: any RemoteRecordAccessor
    private let states: any SyncStateAccessor
    private let accessTokens: any AccessTokenEngine
    private let vaults: any VaultEngine
    private let rule: any NetworkRuleEngine
    private let makeSha256: MakeSha256
    private let now: @Sendable () -> Date

    public init(
        engine: any RecordEngine, store: any RecordStoreAccessor, remote: any RemoteRecordAccessor,
        states: any SyncStateAccessor, accessTokens: any AccessTokenEngine, vaults: any VaultEngine,
        rule: any NetworkRuleEngine, makeSha256: @escaping MakeSha256, now: @escaping @Sendable () -> Date
    ) {
        self.engine = engine
        self.store = store
        self.remote = remote
        self.states = states
        self.accessTokens = accessTokens
        self.vaults = vaults
        self.rule = rule
        self.makeSha256 = makeSha256
        self.now = now
    }

    private var kind: SyncKind { engine.kind }

    public func isOn() throws -> Bool { try states.load(kind).isOn }

    public func turnOff() throws {
        var state = try states.load(kind)
        state.isOn = false
        try states.save(state, kind)
    }

    public func preview() async throws -> SyncPreview {
        try await requireFullAccess()
        try await requireConnection()
        let vault = try vaults.current()
        let links = try states.load(kind).links
        var (records, _) = try await changes(after: 0)
        records.removeAll { $0.deletedAt != nil || links[$0.id] != nil }
        let linked = Set(links.values.map(\.localID))
        var locals = try await store.records().filter { !linked.contains($0.id) }

        var preview = SyncPreview()
        var unmatched: [(SyncRecord, Data)] = []
        for record in records {
            let content: Data
            do {
                content = try vault.openRecord(record, kind)
            } catch SanctuaryError.recordUnavailable {
                // Arrived damaged. The sync that follows asks for it again.
                continue
            } catch {
                preview.refused += 1
                continue
            }
            if let index = locals.firstIndex(where: { engine.match($0.content, content) == .identical }) {
                locals.remove(at: index)
                preview.identical += 1
            } else {
                unmatched.append((record, content))
            }
        }
        // Only once every identical pair is taken, so none of those is offered as a near match.
        for (record, content) in unmatched {
            if let index = locals.firstIndex(where: { engine.match($0.content, content) == .near }) {
                let local = locals.remove(at: index)
                preview.nearMatches.append(
                    .init(
                        recordID: record.id, localID: local.id, local: engine.summary(local.content),
                        server: engine.summary(content)))
            } else {
                preview.toDevice += 1
            }
        }
        preview.toServer = locals.count
        return preview
    }

    public func turnOn(merging: [SyncPreview.NearMatch]) async throws -> SyncResult {
        try await requireFullAccess()
        try await requireConnection()
        var state = try states.load(kind)
        state.isOn = true
        // Everything is looked at again, also after sync was off for a while.
        state.cursor = 0
        if !merging.isEmpty {
            let vault = try vaults.current()
            let (records, _) = try await changes(after: 0)
            let locals = Dictionary(try await store.records().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for match in merging {
                guard let record = records.first(where: { $0.id == match.recordID }), record.deletedAt == nil,
                    let local = locals[match.localID], let content = try? vault.openRecord(record, kind)
                else { continue }
                let merged = engine.merge(local.content, content)
                let kept = try await store.update(local.id, to: merged)
                // An unknown hash: the merged record is sent to the server by the sync that follows.
                state.links[record.id] = SyncLink(localID: kept.id, version: record.version, hash: Data())
            }
        }
        try states.save(state, kind)
        return try await sync(allowingManyDeletes: false)
    }

    public func sync(allowingManyDeletes: Bool) async throws -> SyncResult {
        var state = try states.load(kind)
        guard state.isOn else { return SyncResult() }
        // With only some records visible, the others would look deleted.
        try await requireFullAccess()
        try await requireConnection()
        let vault = try vaults.current()
        let (records, cursor) = try await changes(after: state.cursor)
        var locals = Dictionary(try await store.records().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var gone: Set<UUID> = []
        for (id, link) in state.links where locals[link.localID] == nil {
            if let found = await store.record(link.localID) {
                locals[link.localID] = found
            } else {
                gone.insert(id)
            }
        }
        // Where each record is now, so that the loss of a whole account can be told from deletes.
        for (id, link) in state.links {
            if let local = locals[link.localID] {
                state.links[id]?.source = local.source
            }
        }
        let sources = await store.sources()
        var result = SyncResult()
        var complete = true

        // What changed on the server.
        for record in records {
            try Task.checkCancellation()
            let link = state.links[record.id]
            if link?.version == record.version { continue }
            do {
                if record.deletedAt != nil {
                    guard let link else { continue }
                    // A delete nobody with the key made, or one older than what is here, changes nothing.
                    guard vault.isSignedDelete(record, kind) else { throw SanctuaryError.notFromThisKey }
                    if let seen = link.editedAt, record.editedAt < seen { throw SanctuaryError.notFromThisKey }
                    if let local = locals[link.localID], hash(local.content) != link.hash {
                        // Changed here since: keeping it is the least destructive.
                        state.links[record.id]?.version = record.version
                        continue
                    }
                    if !gone.contains(record.id), locals[link.localID] != nil {
                        try await store.remove(link.localID)
                        locals[link.localID] = nil
                        result.received += 1
                    }
                    state.links[record.id] = nil
                    gone.remove(record.id)
                    continue
                }
                let content = try vault.openRecord(record, kind)
                // Never back to a version older than the one already here.
                if vault.isEncrypting, let seen = link?.editedAt, record.contentEditedAt < seen {
                    throw SanctuaryError.notFromThisKey
                }
                if let link, let local = locals[link.localID] {
                    if hash(local.content) == link.hash {
                        let kept = try await store.update(local.id, to: content)
                        state.links[record.id] = pairing(kept, record.version, record.contentEditedAt)
                        locals[kept.id] = kept
                        result.received += 1
                    }
                    // Changed on both: the change here is sent below, built on the version it was made from, so the
                    // server keeps the other one in Recently deleted.
                } else {
                    // New here, or changed elsewhere after it was deleted here, which keeps it.
                    let linked = Set(state.links.values.map(\.localID))
                    let same = locals.values.first {
                        !linked.contains($0.id) && engine.match($0.content, content) == .identical
                    }
                    let kept: LocalRecord
                    if let same {
                        kept = same
                    } else {
                        kept = try await store.add(content)
                        result.received += 1
                    }
                    locals[kept.id] = kept
                    state.links[record.id] = pairing(kept, record.version, record.contentEditedAt)
                    gone.remove(record.id)
                }
                try states.save(state, kind)
            } catch let error as SanctuaryError where Self.concernsOnlyThisRecord(error) {
                result.failed += 1
                if error == .notFromThisKey {
                    result.refused += 1
                }
                complete = false
            }
        }

        // What changed here.
        if !allowingManyDeletes {
            var held = gone.filter { id in
                state.links[id]?.source.map { !$0.isEmpty && !sources.contains($0) } ?? false
            }
            if gone.count > Self.manyDeletes, gone.count * 2 > state.links.count {
                held = gone
            }
            result.heldDeletes = held.count
            gone.subtract(held)
        }
        var sending: [(UUID, LocalRecord?)] = gone.map { ($0, nil) }
        for (id, link) in state.links {
            if let local = locals[link.localID], hash(local.content) != link.hash {
                sending.append((id, local))
            }
        }
        let linked = Set(state.links.values.map(\.localID))
        sending += locals.values.filter { !linked.contains($0.id) }.sorted { $0.id < $1.id }.map { (UUID(), $0) }

        for (id, local) in sending {
            try Task.checkCancellation()
            let base = state.links[id]?.version
            do {
                let access = try await accessTokens.access()
                // Whole seconds, so that the time signed and the time sent are the same.
                let editedAt = wholeSeconds()
                if let local {
                    let record = try await remote.put(
                        kind, id: id, record: try vault.sealRecord(local.content, kind, id: id, editedAt: editedAt),
                        editedAt: editedAt, baseVersion: base, on: access.server, accessToken: access.accessToken,
                        unmeteredOnly: rule.isUnmeteredOnly())
                    state.links[id] = pairing(local, record.version, editedAt)
                } else {
                    _ = try await remote.delete(
                        kind, id: id, editedAt: editedAt, baseVersion: base, key: vault.publicKey,
                        code: vault.deleteCode(kind, id: id, editedAt: editedAt), on: access.server,
                        accessToken: access.accessToken, unmeteredOnly: rule.isUnmeteredOnly())
                    state.links[id] = nil
                }
                result.sent += 1
                try states.save(state, kind)
            } catch SanctuaryError.fileNotFound {
                // Erased by the server, so there is nothing left to delete.
                state.links[id] = nil
            } catch let error as SanctuaryError where Self.concernsOnlyThisRecord(error) {
                result.failed += 1
                if error == .notFromThisKey {
                    result.refused += 1
                }
            }
        }
        // A change that could not be applied is asked for again.
        if complete {
            state.cursor = cursor
        }
        try states.save(state, kind)
        return result
    }

    public func deleted() async throws -> [DeletedRecord] {
        try await requireConnection()
        let vault = try vaults.current()
        let removed = try await changes(after: 0).0.compactMap { record -> DeletedRecord? in
            guard let deletedAt = record.deletedAt, !record.content.isEmpty,
                let content = try? vault.openRecord(record, kind)
            else { return nil }
            return DeletedRecord(id: record.id, summary: engine.summary(content), deletedAt: deletedAt)
        }
        let replaced = try await replacedRecords().compactMap { version -> DeletedRecord? in
            guard let content = try? vault.openRecord(version.record, kind) else { return nil }
            return DeletedRecord(
                id: version.entryId, summary: engine.summary(content), deletedAt: version.replacedAt,
                replacedRecord: version.record.id)
        }
        return (removed + replaced).sorted { $0.deletedAt > $1.deletedAt }
    }

    public func restore(_ record: DeletedRecord) async throws {
        try await requireConnection()
        let vault = try vaults.current()
        let id = record.replacedRecord ?? record.id
        let current = try await changes(after: 0).0.first { $0.id == id }
        let stored: SyncRecord
        if record.replacedRecord != nil {
            guard let version = try await replacedRecords().first(where: { $0.entryId == record.id }) else {
                throw SanctuaryError.fileNotFound
            }
            stored = version.record
        } else {
            guard let current, !current.content.isEmpty else { throw SanctuaryError.fileNotFound }
            stored = current
        }
        let content = try vault.openRecord(stored, kind)
        let access = try await accessTokens.access()
        // Signed again, for the time it is brought back.
        let editedAt = wholeSeconds()
        _ = try await remote.put(
            kind, id: id, record: try vault.sealRecord(content, kind, id: id, editedAt: editedAt),
            // Built on nothing when an older version takes the place of the current one, so that one is kept too.
            editedAt: editedAt, baseVersion: record.replacedRecord == nil ? current?.version : nil,
            on: access.server, accessToken: access.accessToken, unmeteredOnly: rule.isUnmeteredOnly())
        if record.replacedRecord == nil {
            var state = try states.load(kind)
            // Whatever was linked was deleted: it is to be added again.
            state.links[id] = nil
            try states.save(state, kind)
        }
    }

    private func replacedRecords() async throws -> [ReplacedRecord] {
        let access = try await accessTokens.access()
        return try await remote.replaced(
            kind, on: access.server, accessToken: access.accessToken, unmeteredOnly: rule.isUnmeteredOnly())
    }

    private func wholeSeconds() -> Date {
        Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
    }

    /// "Wi-Fi only" covers contacts and the calendar too. The requests themselves are also kept off mobile data.
    private func requireConnection() async throws {
        if await rule.isHeldBack() {
            throw SanctuaryError.wifiRequired
        }
    }

    private func requireFullAccess() async throws {
        guard await store.requestAccess() == .full else {
            throw SanctuaryError.recordsAccessDenied
        }
    }

    /// Everything that changed, one entry for each record, and where to go on from.
    private func changes(after: Int64) async throws -> ([SyncRecord], Int64) {
        var records: [SyncRecord] = []
        var cursor = after
        var more = true
        while more {
            let access = try await accessTokens.access()
            let page = try await remote.changes(
                kind, after: cursor, on: access.server, accessToken: access.accessToken,
                unmeteredOnly: rule.isUnmeteredOnly())
            records += page.records
            // A page that leads nowhere must not be asked for again.
            more = page.more && page.next > cursor
            cursor = page.next
        }
        let latest = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return (latest.values.sorted { $0.version < $1.version }, cursor)
    }

    private func pairing(_ local: LocalRecord, _ version: Int64, _ editedAt: Date) -> SyncLink {
        var link = SyncLink(localID: local.id, version: version, hash: hash(local.content), source: local.source)
        link.editedAt = editedAt
        return link
    }

    private func hash(_ content: Data) -> Data {
        var hash = makeSha256()
        hash.update(content)
        return hash.digest()
    }

    private static func concernsOnlyThisRecord(_ error: SanctuaryError) -> Bool {
        switch error {
        case .decryptionFailed, .notFromThisKey, .recordTooLarge, .recordUnavailable, .uploadDamaged: true
        default: false
        }
    }
}
