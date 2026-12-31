import Foundation

/// The work on keys that needs no file: tags, codes and headers.
public protocol RekeyEngine: Sendable {
    /// The tag of a file that is stored unencrypted.
    func tag(_ file: RemoteFile, for identity: AgeIdentity) -> FileContentTag
    /// The codes for what the server encrypted.
    func codes(for page: UnsignedPage, with identity: AgeIdentity, publicKey: String) throws -> CodeSet
    /// Locks each item's key to the new key, leaving out those that do not check out with the old one.
    func move(_ page: ReplacementPage, from old: AgeIdentity, to new: AgeIdentity, publicKey: String) -> Moved
}

/// What could be moved to the new key, and what did not check out and was left as it is.
public struct Moved: Sendable {
    public var set: ReplacementSet
    public var failed: [KeyChangeProgress.FailedItem] = []

    public init(set: ReplacementSet, failed: [KeyChangeProgress.FailedItem] = []) {
        self.set = set
        self.failed = failed
    }
}

public struct DefaultRekeyEngine: RekeyEngine {
    private let crypto: any CryptoPrimitives
    private let files: any LocalFileAccessor
    private let makeSha256: MakeSha256

    public init(crypto: any CryptoPrimitives, files: any LocalFileAccessor, makeSha256: @escaping MakeSha256) {
        self.crypto = crypto
        self.files = files
        self.makeSha256 = makeSha256
    }

    public func tag(_ file: RemoteFile, for identity: AgeIdentity) -> FileContentTag {
        let original = FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256)
        return FileContentTag(id: file.id, contentTag: vault(identity).mark(original).sha256.hex)
    }

    public func codes(for page: UnsignedPage, with identity: AgeIdentity, publicKey: String) throws -> CodeSet {
        let vault = vault(identity)
        return CodeSet(
            key: publicKey,
            thumbnails: try page.thumbnails.map {
                .init(
                    fileId: $0.fileId, payloadSha256: $0.payloadSha256,
                    code: vault.thumbnailCode(of: $0.fileId, payloadSha256: try data($0.payloadSha256), identity))
            },
            records: try page.records.map {
                .init(
                    kind: $0.kind, id: $0.id, payloadSha256: $0.payloadSha256,
                    code: vault.recordCode(
                        $0.kind, $0.id, try date($0.contentEditedAt), payloadSha256: try data($0.payloadSha256),
                        identity),
                    deleteCode: $0.deleted ? vault.deleteCode($0.kind, $0.id, try date($0.editedAt), identity) : nil)
            },
            replaced: try page.replaced.map {
                .init(
                    entryId: $0.entryId, payloadSha256: $0.payloadSha256,
                    code: vault.recordCode(
                        $0.kind, $0.id, try date($0.contentEditedAt ?? $0.editedAt),
                        payloadSha256: try data($0.payloadSha256), identity))
            })
    }

    public func move(
        _ page: ReplacementPage, from old: AgeIdentity, to new: AgeIdentity, publicKey: String
    ) -> Moved {
        var set = ReplacementSet(key: publicKey)
        var failed: [KeyChangeProgress.FailedItem] = []
        func fail(_ type: KeyChangeProgress.FailedItem.ItemType, _ id: UUID, _ kind: SyncKind? = nil) {
            failed.append(.init(type: type, id: id, kind: kind, reason: "corrupt"))
        }
        guard let recipient = try? new.recipient(crypto) else { return Moved(set: set) }
        let before = vault(old)
        let after = vault(new)

        /// The header locked to the new key, checked to open with it, and the hash of the one it replaces.
        func moved(_ header: Data) throws -> (header: Data, was: String) {
            let next = try AgeFormat.rekey(header: header, from: old, to: recipient, crypto: crypto)
            guard AgeDecryptor.fileKey(ofHeader: next, for: new, crypto) != nil else {
                throw SanctuaryError.decryptionFailed
            }
            return (next, before.hash(header).hex)
        }

        for file in page.files {
            guard let parts = AgeFormat.split(file.info), let details = try? before.details(file.info, key: nil),
                let sha256 = Data(hex: details.sha256)
            else {
                fail(.file, file.id)
                continue
            }
            let original = FileChecksum(sizeBytes: details.sizeBytes, sha256: sha256)
            guard file.contentTag == before.mark(original).sha256.hex, let header = try? moved(file.header),
                let info = try? moved(parts.header)
            else {
                fail(.file, file.id)
                continue
            }
            set.files.append(
                .init(
                    id: file.id, sha256: file.sha256, header: header.header, info: info.header + parts.payload,
                    contentTag: after.mark(original).sha256.hex))
        }
        for folder in page.folders ?? [] {
            guard before.hash(folder.info).hex == folder.sha256, (try? before.folderPath(folder.info, key: nil)) != nil,
                let parts = AgeFormat.split(folder.info), let header = try? moved(parts.header)
            else {
                fail(.folder, folder.id)
                continue
            }
            set.folders.append(.init(id: folder.id, sha256: folder.sha256, info: header.header + parts.payload))
        }
        for thumbnail in page.thumbnails {
            guard let payload = Data(hex: thumbnail.payloadSha256),
                thumbnail.code == before.thumbnailCode(of: thumbnail.fileId, payloadSha256: payload, old),
                let header = try? moved(thumbnail.header)
            else {
                fail(.thumbnail, thumbnail.fileId)
                continue
            }
            set.thumbnails.append(
                .init(
                    fileId: thumbnail.fileId, payloadSha256: thumbnail.payloadSha256, headerSha256: header.was,
                    header: header.header,
                    code: after.thumbnailCode(of: thumbnail.fileId, payloadSha256: payload, new)))
        }
        for record in page.records {
            guard let payload = Data(hex: record.payloadSha256), let edited = try? date(record.contentEditedAt),
                let changed = try? date(record.editedAt),
                record.code == before.recordCode(record.kind, record.id, edited, payloadSha256: payload, old),
                !record.deleted || record.deleteCode == before.deleteCode(record.kind, record.id, changed, old),
                let header = try? moved(record.header)
            else {
                fail(.record, record.id, record.kind)
                continue
            }
            set.records.append(
                .init(
                    kind: record.kind, id: record.id, payloadSha256: record.payloadSha256, headerSha256: header.was,
                    header: header.header,
                    code: after.recordCode(record.kind, record.id, edited, payloadSha256: payload, new),
                    deleteCode: record.deleted ? after.deleteCode(record.kind, record.id, changed, new) : nil))
        }
        for version in page.replaced {
            guard let payload = Data(hex: version.payloadSha256), let edited = try? date(version.contentEditedAt),
                version.code == before.recordCode(version.kind, version.id, edited, payloadSha256: payload, old),
                let header = try? moved(version.header)
            else {
                fail(.replaced, version.entryId, version.kind)
                continue
            }
            set.replaced.append(
                .init(
                    entryId: version.entryId, payloadSha256: version.payloadSha256, headerSha256: header.was,
                    header: header.header,
                    code: after.recordCode(version.kind, version.id, edited, payloadSha256: payload, new)))
        }
        return Moved(set: set, failed: failed)
    }

    private func vault(_ identity: AgeIdentity) -> Vault {
        Vault(identity: identity, crypto: crypto, files: files, makeSha256: makeSha256)
    }

    private func data(_ hex: String) throws -> Data {
        guard let data = Data(hex: hex) else { throw SanctuaryError.notAFreeHoldServer }
        return data
    }

    private func date(_ text: String) throws -> Date {
        guard let date = ServerDate.parse(text) else { throw SanctuaryError.notAFreeHoldServer }
        return date
    }
}

/// The server sends up to seven decimals, which the system parser does not accept. Whole seconds are enough.
enum ServerDate {
    /// Such as "2026-12", where the device is now.
    static func month(of date: Date?) -> String? {
        date.map { date in
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
        }
    }

    static func parse(_ text: String) -> Date? {
        try? Date(text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression), strategy: .iso8601)
    }
}
