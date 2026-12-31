import Foundation

/// Gives what encryption means for the account that is signed in.
public protocol VaultEngine: Sendable {
    /// Fails when it has not been settled yet, so nothing is ever sent the wrong way.
    func current() throws -> Vault
}

public struct DefaultVaultEngine: VaultEngine {
    private let accounts: any AccountAccessor
    private let keys: any KeyAccessor
    private let crypto: any CryptoPrimitives
    private let files: any LocalFileAccessor
    private let makeSha256: MakeSha256
    private let timeZone: TimeZone

    /// - Parameter timeZone: Decides which day, and so which month, a photo is filed under.
    public init(
        accounts: any AccountAccessor, keys: any KeyAccessor, crypto: any CryptoPrimitives,
        files: any LocalFileAccessor, makeSha256: @escaping MakeSha256, timeZone: TimeZone = .current
    ) {
        self.accounts = accounts
        self.keys = keys
        self.crypto = crypto
        self.files = files
        self.makeSha256 = makeSha256
        self.timeZone = timeZone
    }

    public func current() throws -> Vault {
        guard let server = try accounts.load()?.connection.server else {
            throw SanctuaryError.signInExpired
        }
        var identity: AgeIdentity?
        var previous: AgeIdentity?
        switch try keys.choice(for: server) {
        case nil: throw SanctuaryError.encryptionNotSetUp
        case .off: break
        case .on(let publicKey):
            // The key must be the one that was settled on, whatever is stored under it.
            guard let found = try stored(publicKey) else { throw SanctuaryError.encryptionNotSetUp }
            identity = found
            // While the key is being replaced, part of the account is still locked to the one before.
            previous = try keys.previousKey(for: server).flatMap(stored)
        }
        return Vault(
            identity: identity, previous: previous, crypto: crypto, files: files, makeSha256: makeSha256,
            timeZone: timeZone)
    }

    private func stored(_ publicKey: String) throws -> AgeIdentity? {
        guard let found = try keys.identity(for: publicKey).flatMap({ AgeIdentity($0) }),
            try found.recipient(crypto).text == publicKey
        else { return nil }
        return found
    }
}

/// How files are sent, recognised and read back. With encryption off, everything passes through unchanged.
public struct Vault: Sendable {
    /// A file ready to be sent.
    public struct Sealed: Sendable {
        public let file: FileToUpload
        /// Of what is sent.
        public let checksum: FileChecksum
        /// Whether `file` is a copy of its own, to be removed once sent.
        public let isCopy: Bool
    }

    private let identity: AgeIdentity?
    private let previous: AgeIdentity?
    /// The keys held, each with its public key.
    private let holders: [(identity: AgeIdentity, publicKey: String)]
    private let crypto: any CryptoPrimitives
    private let files: any LocalFileAccessor
    private let makeSha256: MakeSha256
    private let timeZone: TimeZone

    init(
        identity: AgeIdentity?, previous: AgeIdentity? = nil, crypto: any CryptoPrimitives,
        files: any LocalFileAccessor, makeSha256: @escaping MakeSha256, timeZone: TimeZone = .current
    ) {
        self.identity = identity
        self.previous = previous
        // Worked out once, as reading a long list of files needs it for each.
        holders = [identity, previous].compactMap { $0 }.compactMap { held in
            (try? held.recipient(crypto).text).map { (held, $0) }
        }
        self.crypto = crypto
        self.files = files
        self.makeSha256 = makeSha256
        self.timeZone = timeZone
    }

    public var isEncrypting: Bool { identity != nil }

    /// The key that new content is encrypted for.
    public var publicKey: String? { identity.flatMap { try? $0.recipient(crypto).text } }

    /// What an original with this checksum is recognised by among the server's files.
    public func mark(_ checksum: FileChecksum) -> FileChecksum {
        guard let identity else { return checksum }
        return FileChecksum(sizeBytes: 0, sha256: tag(checksum, identity))
    }

    /// The same for a file on the server. It equals `mark` of its original.
    public func mark(of file: RemoteFile) -> FileChecksum {
        if let original = file.original {
            return mark(original)
        }
        if identity != nil, let tag = file.contentTag {
            return FileChecksum(sizeBytes: 0, sha256: tag)
        }
        // Not encrypted: what is stored is the original.
        return mark(FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256))
    }

    /// Fills in what the server is not told about an encrypted file. A file whose details cannot be read is marked
    /// as such and left otherwise as it is, so that it can still be seen and deleted.
    public func reveal(_ file: RemoteFile) -> RemoteFile {
        guard let info = file.info else { return file }
        var file = file
        guard let details = try? details(info, key: file.key), let sha256 = Data(hex: details.sha256),
            let holder = holder(of: file.key),
            // Only someone with the private key can make the tag, so this ties the details to the file.
            file.contentTag == tag(FileChecksum(sizeBytes: details.sizeBytes, sha256: sha256), holder)
        else {
            file.isUnreadable = true
            file.name = "Cannot be opened"
            return file
        }
        file.name = Self.safeName(details.name)
        file.contentType = details.contentType
        file.takenAt = details.takenAt.flatMap(Self.date)
        file.takenAtText = details.takenAt
        // The text starts with the date where the photo was taken.
        file.takenMonth = details.takenAt.map { String($0.prefix(7)) }
        file.folder = details.folder
            ?? file.takenMonth.map { $0.replacingOccurrences(of: "-", with: "/") } ?? "Undated"
        file.original = FileChecksum(sizeBytes: details.sizeBytes, sha256: sha256)
        file.editOf = file.editOf ?? details.editOf
        return file
    }

    func details(_ info: Data, key: String?) throws -> FileDetails {
        guard let holder = holder(of: key) else { throw SanctuaryError.decryptionFailed }
        return try JSONDecoder().decode(FileDetails.self, from: decrypt(info, holder))
    }

    /// The path in a stored folder's encrypted details.
    public func folderPath(_ info: Data, key: String?) throws -> String {
        guard let holder = holder(of: key) else { throw SanctuaryError.decryptionFailed }
        return try JSONDecoder().decode(FolderDetails.self, from: decrypt(info, holder)).path
    }

    /// A stored folder's path, encrypted. Only for an account that encrypts.
    public func sealFolder(_ path: String) throws -> SealedRecord {
        guard let identity else { throw SanctuaryError.encryptionNotSetUp }
        return SealedRecord(
            content: try encrypt(JSONEncoder().encode(FolderDetails(path: path)), identity),
            key: try identity.recipient(crypto).text)
    }

    /// A stored file's details under another name or folder, encrypted anew. Only for an account that encrypts.
    /// - Parameter folder: Empty for the top.
    public func sealDetails(of file: RemoteFile, name: String, folder: String) throws -> SealedRecord {
        guard let identity else { throw SanctuaryError.encryptionNotSetUp }
        guard !file.isUnreadable else { throw SanctuaryError.fileUnreadable }
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
            .year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon)
        let dated = file.takenMonth.map { $0.replacingOccurrences(of: "-", with: "/") } ?? "Undated"
        let details = FileDetails(
            name: name, contentType: file.contentType, takenAt: file.takenAtText ?? file.takenAt?.formatted(style),
            // Nil leaves it filed by its date.
            folder: folder == dated ? nil : folder.isEmpty ? Folders.top : folder,
            sha256: (file.original?.sha256 ?? file.sha256).hex,
            sizeBytes: file.original?.sizeBytes ?? file.sizeBytes, editOf: file.editOf)
        return SealedRecord(
            content: try encrypt(JSONEncoder().encode(details), identity), key: try identity.recipient(crypto).text)
    }

    /// Encrypts a file for sending. The same content always gives the same bytes, so an interrupted upload can be
    /// continued later and is never stored twice.
    public func seal(_ file: FileToUpload, checksum: FileChecksum) throws -> Sealed {
        guard let identity else { return Sealed(file: file, checksum: checksum, isCopy: false) }
        let destination = try files.newFile()
        do {
            var encryptor = try AgeEncryptor(
                recipient: identity.recipient(crypto), crypto: crypto, secrets: secrets(checksum, identity))
            var original = makeSha256()
            var sealedHash = makeSha256()
            var sealedBytes: Int64 = 0
            try files.write(destination) { write in
                func emit(_ data: Data) throws {
                    sealedHash.update(data)
                    sealedBytes += Int64(data.count)
                    try write(data)
                }
                try files.read(file.url) {
                    original.update($0)
                    try encryptor.update($0, emit: emit)
                }
                try encryptor.finish(emit: emit)
            }
            // The secrets belong to this content only.
            guard original.digest() == checksum.sha256 else { throw SanctuaryError.uploadDamaged }
            var sealed = file
            sealed.url = destination
            sealed.contentTag = tag(checksum, identity)
            sealed.key = try identity.recipient(crypto).text
            let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
                .year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon)
            let details = FileDetails(
                name: file.name, contentType: file.contentType, takenAt: file.takenAt?.formatted(style),
                folder: file.folder, sha256: checksum.sha256.hex, sizeBytes: checksum.sizeBytes, editOf: file.editOf)
            sealed.info = try encrypt(JSONEncoder().encode(details), identity)
            return Sealed(
                file: sealed, checksum: FileChecksum(sizeBytes: sealedBytes, sha256: sealedHash.digest()),
                isCopy: true)
        } catch {
            files.remove(destination)
            throw error
        }
    }

    /// Turns a downloaded copy, already checked against the server's checksum, into the original, and checks that it
    /// is the content that was sent. Returns the copy itself when there is nothing to decrypt.
    public func open(_ copy: URL, of file: RemoteFile) throws -> URL {
        guard let current = identity else { return copy }
        // A file without a key is stored as it is, which happens while encryption is being turned on. Its tag, made
        // with the private key, still has to fit, so the server cannot pass something else off as the user's.
        guard file.key != nil else {
            var hash = makeSha256()
            var bytes: Int64 = 0
            try files.read(copy) {
                hash.update($0)
                bytes += Int64($0.count)
            }
            guard file.contentTag == tag(FileChecksum(sizeBytes: bytes, sha256: hash.digest()), current) else {
                throw SanctuaryError.downloadDamaged
            }
            return copy
        }
        guard let identity = holder(of: file.key) else { throw SanctuaryError.decryptionFailed }
        let destination = try files.newFile()
        do {
            var decryptor = AgeDecryptor(identity: identity, crypto: crypto)
            var hash = makeSha256()
            var bytes: Int64 = 0
            try files.write(destination) { write in
                func emit(_ data: Data) throws {
                    hash.update(data)
                    bytes += Int64(data.count)
                    try write(data)
                }
                try files.read(copy) { try decryptor.update($0, emit: emit) }
                try decryptor.finish(emit: emit)
            }
            guard file.contentTag == tag(FileChecksum(sizeBytes: bytes, sha256: hash.digest()), identity) else {
                throw SanctuaryError.downloadDamaged
            }
            files.remove(copy)
            return destination
        } catch {
            files.remove(destination)
            throw error
        }
    }

    /// Encrypts a file's picture. Anyone with the public key can encrypt, so a code that needs the private key goes
    /// with it, tying it to that file.
    public func sealThumbnail(_ picture: Data, of file: RemoteFile) throws -> SealedRecord {
        guard let identity else { return SealedRecord(content: picture) }
        let content = try encrypt(picture, identity)
        guard let payload = AgeFormat.split(content)?.payload else { throw SanctuaryError.decryptionFailed }
        return SealedRecord(
            content: content, key: try identity.recipient(crypto).text,
            code: thumbnailCode(of: file.id, payloadSha256: hash(payload), identity))
    }

    public func openThumbnail(_ stored: SealedRecord, of file: RemoteFile) throws -> Data {
        guard identity != nil else { return stored.content }
        guard let holder = holder(of: stored.key), let payload = AgeFormat.split(stored.content)?.payload,
            stored.code == thumbnailCode(of: file.id, payloadSha256: hash(payload), holder)
        else { throw SanctuaryError.notFromThisKey }
        return try decrypt(stored.content, holder)
    }

    /// Encrypts a contact or event. The code covers the kind, the record's id, when it was edited and the content,
    /// so the server can neither make up a record nor pass one off as another.
    public func sealRecord(_ content: Data, _ kind: SyncKind, id: UUID, editedAt: Date) throws -> SealedRecord {
        guard let identity else { return SealedRecord(content: content, sha256: hash(content).hex) }
        let sealed = try encrypt(content, identity)
        guard let payload = AgeFormat.split(sealed)?.payload else { throw SanctuaryError.decryptionFailed }
        return SealedRecord(
            content: sealed, key: try identity.recipient(crypto).text,
            code: recordCode(kind, id, editedAt, payloadSha256: hash(payload), identity), sha256: hash(sealed).hex)
    }

    /// The content of a record, when it was made with this account's key.
    public func openRecord(_ record: SyncRecord, _ kind: SyncKind) throws -> Data {
        // The server has lost it, or erased it. Either way there is nothing to use.
        if record.content.isEmpty { throw SanctuaryError.recordUnavailable }
        guard identity != nil else {
            // Damaged on the way from the server: nothing of it is used, and it is asked for again.
            if let expected = record.contentSha256, hash(record.content).hex != expected {
                throw SanctuaryError.recordUnavailable
            }
            return record.content
        }
        guard let holder = holder(of: record.key), record.key != nil,
            let payload = AgeFormat.split(record.content)?.payload,
            record.code == recordCode(
                kind, record.id, record.contentEditedAt, payloadSha256: hash(payload), holder)
        else { throw SanctuaryError.notFromThisKey }
        return try decrypt(record.content, holder)
    }

    /// The code that goes with a delete. Nil when not encrypting.
    public func deleteCode(_ kind: SyncKind, id: UUID, editedAt: Date) -> String? {
        identity.map { deleteCode(kind, id, editedAt, $0) }
    }

    /// Whether a delete was made with this account's key. Without encryption there is nothing to check.
    public func isSignedDelete(_ record: SyncRecord, _ kind: SyncKind) -> Bool {
        guard identity != nil else { return true }
        return [identity, previous].compactMap { $0 }.contains {
            record.deleteCode == deleteCode(kind, record.id, record.editedAt, $0)
        }
    }

    /// The private key that opens what is marked with `publicKey`. Nil marks nothing, so the current one is used.
    private func holder(of publicKey: String?) -> AgeIdentity? {
        guard let publicKey else { return identity }
        return holders.first { $0.publicKey == publicKey }?.identity
    }

    func thumbnailCode(of id: UUID, payloadSha256: Data, _ identity: AgeIdentity) -> String {
        code("thumbnail-code", Data("\(id.uuidString.lowercased())\n".utf8) + payloadSha256, identity)
    }

    func recordCode(
        _ kind: SyncKind, _ id: UUID, _ editedAt: Date, payloadSha256: Data, _ identity: AgeIdentity
    ) -> String {
        code("record-code", Self.named(kind, id, editedAt) + payloadSha256, identity)
    }

    func deleteCode(_ kind: SyncKind, _ id: UUID, _ editedAt: Date, _ identity: AgeIdentity) -> String {
        code("delete-code", Self.named(kind, id, editedAt), identity)
    }

    private static func named(_ kind: SyncKind, _ id: UUID, _ editedAt: Date) -> Data {
        let seconds = Int64(editedAt.timeIntervalSince1970.rounded(.down))
        return Data("\(kind.rawValue)\n\(id.uuidString.lowercased())\n".utf8)
            + withUnsafeBytes(of: seconds.bigEndian) { Data($0) }
    }

    private func code(_ purpose: String, _ signed: Data, _ identity: AgeIdentity) -> String {
        crypto.authenticate(signed, key: derive(purpose, identity, bytes: 32)).hex
    }

    func hash(_ data: Data) -> Data {
        var hash = makeSha256()
        hash.update(data)
        return hash.digest()
    }

    /// A name from the details is used for a file on this device, so it must not lead anywhere else.
    private static func safeName(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty || last == "." || last == ".." ? "file" : last
    }

    private static func date(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }

    private func encrypt(_ data: Data, _ identity: AgeIdentity) throws -> Data {
        var encryptor = try AgeEncryptor(recipient: identity.recipient(crypto), crypto: crypto)
        var sealed = Data()
        try encryptor.update(data) { sealed.append($0) }
        try encryptor.finish { sealed.append($0) }
        return sealed
    }

    private func decrypt(_ data: Data, _ identity: AgeIdentity) throws -> Data {
        var decryptor = AgeDecryptor(identity: identity, crypto: crypto)
        var opened = Data()
        try decryptor.update(data) { opened.append($0) }
        try decryptor.finish { opened.append($0) }
        return opened
    }

    private func derive(_ purpose: String, _ identity: AgeIdentity, salt: Data = Data(), bytes: Int) -> Data {
        crypto.deriveKey(from: identity.secret, salt: salt, info: Data("freehold/v1/\(purpose)".utf8), bytes: bytes)
    }

    /// Recognises content without telling the server what it is.
    private func tag(_ checksum: FileChecksum, _ identity: AgeIdentity) -> Data {
        let size = withUnsafeBytes(of: checksum.sizeBytes.bigEndian) { Data($0) }
        return crypto.authenticate(checksum.sha256 + size, key: derive("content-tag", identity, bytes: 32))
    }

    private func secrets(_ checksum: FileChecksum, _ identity: AgeIdentity) -> AgeFormat.Secrets {
        AgeFormat.Secrets(
            fileKey: derive("file-key", identity, salt: checksum.sha256, bytes: 16),
            ephemeralKey: derive("ephemeral-key", identity, salt: checksum.sha256, bytes: 32),
            nonce: derive("payload-nonce", identity, salt: checksum.sha256, bytes: 16))
    }
}
