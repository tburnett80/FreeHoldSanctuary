import Foundation

/// Where a change to the account's encryption stands, and what the user has to decide.
public struct KeyChange: Equatable, Sendable {
    public let progress: KeyChangeProgress
    /// The server asks for codes on content this device did not ask it to convert. Nothing is signed unless the user
    /// says they turned encryption on themselves.
    public let needsSigningConsent: Bool
    /// Items that did not check out against the old key, so they were not moved.
    public let unverified: [KeyChangeProgress.FailedItem]
    /// Items that are locked to a key other than the account's.
    public let others: OtherKeyItems?

    public init(
        progress: KeyChangeProgress, needsSigningConsent: Bool = false,
        unverified: [KeyChangeProgress.FailedItem] = [], others: OtherKeyItems? = nil
    ) {
        self.unverified = unverified
        self.progress = progress
        self.needsSigningConsent = needsSigningConsent
        self.others = others
    }
}

/// Encrypts an account that has data, and moves an encrypted one to another key. No file goes through the device.
public protocol KeyChangeManager: Sendable {
    /// Turns encryption on for this private key, whether the account has data or not.
    func encrypt(with identity: String) async throws
    /// Where things stand, after doing this device's part: codes during a conversion it started, or the headers
    /// during a key swap. Nil when the server has nothing to say.
    func advance() async throws -> KeyChange?
    /// Where things stand, without doing anything about it.
    func progress() async throws -> KeyChangeProgress?
    /// The user turned encryption on from a device or installation that can no longer finish it.
    func consentToSigning() async throws
    func replaceKey(with identity: String) async throws
    func cancelReplacement() async throws
    /// Erases an item that could not be converted or checked. Only ever on the user's word.
    func erase(_ item: KeyChangeProgress.FailedItem) async throws
}

public struct DefaultKeyChangeManager: KeyChangeManager {
    private static let tagBatch = 500

    private let accessTokens: any AccessTokenEngine
    private let accountKeys: any AccountKeyAccessor
    private let changes: any KeyChangeAccessor
    private let remoteFiles: any RemoteFileAccessor
    private let records: any RemoteRecordAccessor
    private let keys: any KeyAccessor
    private let rekeying: any RekeyEngine
    private let uploadIds: any UploadIdAccessor
    private let accounts: any AccountAccessor
    private let crypto: any CryptoPrimitives

    public init(
        accessTokens: any AccessTokenEngine, accountKeys: any AccountKeyAccessor, changes: any KeyChangeAccessor,
        remoteFiles: any RemoteFileAccessor, records: any RemoteRecordAccessor, keys: any KeyAccessor,
        rekeying: any RekeyEngine, uploadIds: any UploadIdAccessor, accounts: any AccountAccessor,
        crypto: any CryptoPrimitives
    ) {
        self.accessTokens = accessTokens
        self.accountKeys = accountKeys
        self.changes = changes
        self.remoteFiles = remoteFiles
        self.records = records
        self.keys = keys
        self.rekeying = rekeying
        self.uploadIds = uploadIds
        self.accounts = accounts
        self.crypto = crypto
    }

    public func encrypt(with text: String) async throws {
        let (identity, publicKey) = try read(text)
        let server = try server()
        // Kept before the server hears of it, so there is never a public key whose private one is lost.
        try keys.save(identity: identity.text, for: publicKey)
        // Noted first, so this device finishes the job even if it is closed right after the server started.
        try keys.saveStartedConversion(publicKey, for: server)
        var tries = 0
        while true {
            try await tagFiles(for: identity, publicKey: publicKey)
            let access = try await accessTokens.access()
            do {
                try await confirmed(publicKey) {
                    try await accountKeys.setPublicKey(publicKey, on: access.server, accessToken: access.accessToken)
                }
                break
            } catch SanctuaryError.contentTagsMissing where tries < 3 {
                // Another device stored something meanwhile.
                tries += 1
            }
        }
        try keys.save(.on(publicKey: publicKey), for: server)
        // With nothing to convert there will be nothing to sign, and no later request to is this device's. Contacts
        // and events are converted as well as files, so only the server can tell.
        if let now = try? await progress(), now.state == .on {
            try keys.saveStartedConversion(nil, for: server)
        }
        // What was sent so far was not encrypted, so no upload of it can be continued.
        try uploadIds.removeAll()
    }

    public func advance() async throws -> KeyChange? {
        let server = try server()
        let access = try await accessTokens.access()
        guard var progress = try await changes.progress(on: access.server, accessToken: access.accessToken) else {
            return nil
        }
        guard case .on(let publicKey) = try keys.choice(for: server), let identity = try identity(for: publicKey)
        else { return KeyChange(progress: progress) }

        if progress.state == .replacing || progress.state == .cancelling {
            if let previous = progress.previousKey {
                try keys.savePreviousKey(previous, for: server)
            }
        }
        var unverified: [KeyChangeProgress.FailedItem] = []
        switch progress.state {
        case .signing:
            // Signing made-up content would pass it off as the user's, so it is done only for a conversion this
            // device asked for.
            guard try keys.startedConversion(for: server) == publicKey else {
                return KeyChange(progress: progress, needsSigningConsent: true)
            }
            try await finishing { try await sign(with: identity, publicKey: publicKey) }
            progress = try await self.progress() ?? progress
        case .replacing:
            if let old = try progress.previousKey.flatMap({ try self.identity(for: $0) }) {
                try await finishing { unverified = try await move(from: old, to: identity, publicKey: publicKey) }
                progress = try await self.progress() ?? progress
            }
        default:
            break
        }

        var others: OtherKeyItems?
        if progress.state == .on {
            // Done: the codes asked for once are not asked for again.
            try keys.saveStartedConversion(nil, for: server)
            let access = try await accessTokens.access()
            let found = try await changes.otherKeyItems(on: access.server, accessToken: access.accessToken)
            others = found.isEmpty ? nil : found
            // After a cancelled swap some items are locked to the key that was dropped. It goes on opening them.
            if found.isEmpty {
                try keys.savePreviousKey(nil, for: server)
            }
        }
        return KeyChange(progress: progress, unverified: unverified, others: others)
    }

    public func consentToSigning() async throws {
        let server = try server()
        guard case .on(let publicKey) = try keys.choice(for: server) else { return }
        try keys.saveStartedConversion(publicKey, for: server)
    }

    public func replaceKey(with text: String) async throws {
        let (identity, publicKey) = try read(text)
        let server = try server()
        guard case .on(let current) = try keys.choice(for: server), current != publicKey else {
            throw SanctuaryError.invalidKey
        }
        // Without the old key nothing could be moved.
        guard try self.identity(for: current) != nil else { throw SanctuaryError.encryptionNotSetUp }
        try keys.save(identity: identity.text, for: publicKey)
        let access = try await accessTokens.access()
        try await confirmed(publicKey) {
            try await changes.replaceKey(with: publicKey, on: access.server, accessToken: access.accessToken)
        }
        try keys.savePreviousKey(current, for: server)
        try keys.save(.on(publicKey: publicKey), for: server)
        try uploadIds.removeAll()
    }

    public func cancelReplacement() async throws {
        let server = try server()
        // The old key is the account's key again, so it has to be here before the server is told.
        guard case .on(let new) = try keys.choice(for: server), let old = try keys.previousKey(for: server),
            try identity(for: old) != nil
        else { throw SanctuaryError.encryptionNotSetUp }
        let access = try await accessTokens.access()
        try await confirmed(old) {
            try await changes.cancelReplacement(on: access.server, accessToken: access.accessToken)
        }
        try keys.save(.on(publicKey: old), for: server)
        // What was first stored with the new key can still be opened with it.
        try keys.savePreviousKey(new, for: server)
        try uploadIds.removeAll()
    }

    public func erase(_ item: KeyChangeProgress.FailedItem) async throws {
        let access = try await accessTokens.access()
        switch item.type {
        case .thumbnail:
            // The photo itself is fine, and a later backup sends a new picture.
            try await remoteFiles.deleteThumbnail(of: item.id, on: access.server, accessToken: access.accessToken)
        case .file:
            try await remoteFiles.delete(id: item.id, from: access.server, accessToken: access.accessToken)
            try await remoteFiles.erase(id: item.id, from: access.server, accessToken: access.accessToken)
        case .folder:
            // Only its stored name. No file is touched.
            try await remoteFiles.deleteFolder(id: item.id, on: access.server, accessToken: access.accessToken)
        case .record:
            guard let kind = item.kind else { return }
            try await records.eraseRecord(
                kind, id: item.id, on: access.server, accessToken: access.accessToken)
        case .replaced:
            guard let kind = item.kind else { return }
            try await records.eraseReplaced(
                kind, entryId: item.id, on: access.server, accessToken: access.accessToken)
        }
    }

    public func progress() async throws -> KeyChangeProgress? {
        let access = try await accessTokens.access()
        return try await changes.progress(on: access.server, accessToken: access.accessToken)
    }

    /// Runs a request that makes `publicKey` the account's key. Its answer can get lost after the server did it, and
    /// asking again is then refused, so what counts is the key the account has.
    private func confirmed(_ publicKey: String, _ request: () async throws -> Void) async throws {
        do {
            try await request()
        } catch {
            guard let access = try? await accessTokens.access(),
                let held = try? await accountKeys.publicKey(on: access.server, accessToken: access.accessToken),
                held == .key(publicKey)
            else { throw error }
        }
    }

    /// Does this device's part of a change. A failure after the server has finished, such as a lost answer to the last
    /// request, is none.
    private func finishing(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch {
            guard (try? await progress())?.state == .on else { throw error }
        }
    }

    private func tagFiles(for identity: AgeIdentity, publicKey: String) async throws {
        var tags: [FileContentTag] = []
        for list in [remoteFiles.list, remoteFiles.listDeleted] {
            var after: UUID?
            repeat {
                let access = try await accessTokens.access()
                let page = try await list(after, access.server, access.accessToken)
                tags += page.files.filter { $0.key == nil }.map { rekeying.tag($0, for: identity) }
                after = page.files.isEmpty ? nil : page.next
            } while after != nil
        }
        for start in stride(from: 0, to: tags.count, by: Self.tagBatch) {
            let access = try await accessTokens.access()
            try await changes.setContentTags(
                Array(tags[start..<min(start + Self.tagBatch, tags.count)]), publicKey: publicKey,
                on: access.server, accessToken: access.accessToken)
        }
    }

    private func sign(with identity: AgeIdentity, publicKey: String) async throws {
        var after: String?
        repeat {
            try Task.checkCancellation()
            let access = try await accessTokens.access()
            let page = try await changes.unsigned(after: after, on: access.server, accessToken: access.accessToken)
            if !page.isEmpty {
                let codes = try rekeying.codes(for: page, with: identity, publicKey: publicKey)
                try await changes.sendCodes(codes, on: access.server, accessToken: access.accessToken)
            }
            after = page.next
        } while after != nil
    }

    private func move(
        from old: AgeIdentity, to new: AgeIdentity, publicKey: String
    ) async throws -> [KeyChangeProgress.FailedItem] {
        var failed: [KeyChangeProgress.FailedItem] = []
        var after: String?
        repeat {
            try Task.checkCancellation()
            let access = try await accessTokens.access()
            let page = try await changes.replacementItems(
                after: after, on: access.server, accessToken: access.accessToken)
            // An item that does not check out is left out, and the server keeps it as it is.
            let moved = rekeying.move(page, from: old, to: new, publicKey: publicKey)
            failed += moved.failed
            if moved.set.count > 0 {
                try await changes.sendReplacement(moved.set, on: access.server, accessToken: access.accessToken)
            }
            after = page.next
        } while after != nil
        return failed
    }

    private func read(_ text: String) throws -> (AgeIdentity, String) {
        guard let identity = AgeIdentity(text) else { throw SanctuaryError.invalidKey }
        return (identity, try identity.recipient(crypto).text)
    }

    private func identity(for publicKey: String) throws -> AgeIdentity? {
        guard let identity = try keys.identity(for: publicKey).flatMap({ AgeIdentity($0) }),
            try identity.recipient(crypto).text == publicKey
        else { return nil }
        return identity
    }

    private func server() throws -> URL {
        guard let server = try accounts.load()?.connection.server else { throw SanctuaryError.signInExpired }
        return server
    }
}
