import Foundation

public protocol BackupManager: Sendable {
    /// The user's files on the server, newest first.
    func files() async throws -> [RemoteFile]
    /// Whether "Wi-Fi only" keeps files from being sent or fetched just now.
    func isHeldBack() async -> Bool
    /// Local copies of an item's originals, as automatic backup would send them: same content, names, date and group.
    /// Empty when the app may not see the item.
    func originals(ofItem id: String) async throws -> [FileToUpload]
    /// The file on the server with this content, whatever its name. One in Recently deleted has an `eraseAt`.
    func existing(_ file: FileToUpload) async throws -> RemoteFile?
    /// The folders on the server that hold files. Nil when the server does not let one be chosen.
    func folders() async throws -> [String]?
    /// Uploads a local copy and removes it once the server has it. After an error the copy stays, so the same upload
    /// can be tried again.
    func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> RemoteFile
    /// Downloads a file and returns the local copy, only when it is identical to what was uploaded.
    func download(_ file: RemoteFile) async throws -> URL
    /// Removes a local copy that is no longer needed.
    func discard(_ copy: URL)
}

public struct DefaultBackupManager: BackupManager {
    private let accessTokens: any AccessTokenEngine
    private let checksums: any ChecksumEngine
    private let remoteFiles: any RemoteFileAccessor
    private let localFiles: any LocalFileAccessor
    private let uploader: any UploadEngine
    private let rule: any NetworkRuleEngine
    private let photos: any PhotoLibraryAccessor
    private let uploadIds: any UploadIdAccessor
    private let thumbnails: any ThumbnailEngine
    private let cache: any ChecksumCacheAccessor
    private let vaults: any VaultEngine

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor, uploader: any UploadEngine, rule: any NetworkRuleEngine,
        photos: any PhotoLibraryAccessor, uploadIds: any UploadIdAccessor,
        thumbnails: any ThumbnailEngine, cache: any ChecksumCacheAccessor, vaults: any VaultEngine
    ) {
        self.vaults = vaults
        self.cache = cache
        self.thumbnails = thumbnails
        self.photos = photos
        self.uploadIds = uploadIds
        self.rule = rule
        self.uploader = uploader
        self.accessTokens = accessTokens
        self.checksums = checksums
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
    }

    public func files() async throws -> [RemoteFile] {
        try await all(remoteFiles.list)
    }

    /// Every page of one of the server's lists, newest first.
    private func all(_ list: (UUID?, URL, String) async throws -> RemoteFilePage) async throws -> [RemoteFile] {
        let access = try await accessTokens.access()
        var files: [RemoteFile] = []
        var after: UUID?
        repeat {
            let page = try await list(after, access.server, access.accessToken)
            let vault = try? vaults.current()
            files += page.files.map { vault?.reveal($0) ?? $0 }
            // An empty page cannot lead anywhere, so never ask for another after it.
            after = page.files.isEmpty ? nil : page.next
        } while after != nil
        return files.reversed()
    }

    public func isHeldBack() async -> Bool { await rule.isHeldBack() }

    public func folders() async throws -> [String]? {
        // The server does not know the folders of encrypted files.
        if (try? vaults.current())?.isEncrypting == true {
            return Set(try await files().compactMap(\.folder)).sorted()
        }
        let access = try await accessTokens.access()
        return try await remoteFiles.folders(on: access.server, accessToken: access.accessToken)
    }

    public func originals(ofItem id: String) async throws -> [FileToUpload] {
        guard [.limited, .full].contains(photos.access()), let item = try await photos.items(ids: [id]).first else {
            return []
        }
        let group = item.resources.count > 1 ? UUID() : nil
        var files: [FileToUpload] = []
        do {
            for resource in item.resources {
                let copy = try localFiles.newFile()
                do {
                    try await photos.export(resource, ofItem: item.id, to: copy)
                    files.append(
                        FileToUpload(
                            url: try localFiles.rename(copy, to: resource.name), name: resource.name,
                            contentType: resource.contentType, takenAt: item.takenAt, groupID: group,
                            libraryID: item.id, originalKey: item.key(of: resource)))
                } catch {
                    localFiles.remove(copy)
                    throw error
                }
            }
        } catch {
            files.forEach { localFiles.remove($0.url) }
            throw error
        }
        return files
    }

    public func existing(_ file: FileToUpload) async throws -> RemoteFile? {
        let checksum = try await checksums.checksum(of: file.url)
        let vault = try vaults.current()
        let mark = vault.mark(checksum)
        func same(_ stored: RemoteFile) -> Bool { vault.mark(of: stored) == mark }
        if let stored = try await files().first(where: same) {
            remember(checksum, of: file)
            return stored
        }
        return try await all(remoteFiles.listDeleted).first(where: same)
    }

    public func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws
        -> RemoteFile
    {
        var sending = file
        sending.unmeteredOnly = rule.isUnmeteredOnly()
        let checksum = try await checksums.checksum(of: file.url)
        let sealed = try vaults.current().seal(sending, checksum: checksum)
        defer {
            if sealed.isCopy {
                localFiles.remove(sealed.file.url)
            }
        }
        sending = sealed.file
        // Only now, because a large file takes a while to read and the token may expire meanwhile.
        let access = try await accessTokens.access()
        // One ID for the same content, shared with automatic backup, so the server never stores it twice.
        let remembered = try uploadIds.load()[checksum]
        if let remembered {
            sending = sending.withID(remembered)
        } else {
            try uploadIds.save(sending.id, for: checksum)
        }
        let stored: RemoteFile
        do {
            stored = try await send(sending, sealed.checksum, access, progress)
        } catch SanctuaryError.uploadDamaged where remembered != nil {
            // The ID is used up, for example by a file erased since.
            sending = sending.withID(UUID())
            try uploadIds.save(sending.id, for: checksum)
            stored = try await send(sending, sealed.checksum, access, progress)
        }
        localFiles.remove(file.url)
        remember(checksum, of: file)
        await thumbnails.share(stored, ofItem: file.libraryID, to: access, unmeteredOnly: sending.unmeteredOnly)
        return (try? vaults.current())?.reveal(stored) ?? stored
    }

    /// It only saves reading the original again, so a failure costs nothing else.
    private func remember(_ checksum: FileChecksum, of file: FileToUpload) {
        guard let key = file.originalKey else { return }
        try? cache.save(checksum, for: key)
    }

    private func send(
        _ file: FileToUpload, _ checksum: FileChecksum, _ access: Access,
        _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        // This may be another try with the same file.
        let stored = try await uploader.upload(file, checksum: checksum, to: access, resuming: true, progress: progress)
        // The local copy may be the only other one, so trust nothing but the server's own record of it.
        guard stored.id == file.id, stored.sha256 == checksum.sha256, stored.sizeBytes == checksum.sizeBytes else {
            throw SanctuaryError.uploadDamaged
        }
        return stored
    }

    public func download(_ file: RemoteFile) async throws -> URL {
        guard await !rule.isHeldBack() else {
            throw SanctuaryError.wifiRequired
        }
        let access = try await accessTokens.access()
        let copy = try localFiles.newFile()
        do {
            try await remoteFiles.download(
                id: file.id, from: access.server, accessToken: access.accessToken, to: copy,
                unmeteredOnly: rule.isUnmeteredOnly())
            let checksum = try await checksums.checksum(of: copy)
            guard checksum == FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256) else {
                throw SanctuaryError.downloadDamaged
            }
            let original = try vaults.current().open(copy, of: file)
            do {
                return try localFiles.rename(original, to: file.name)
            } catch {
                localFiles.remove(original)
                throw error
            }
        } catch {
            localFiles.remove(copy)
            // The connection may have changed on the way.
            if error as? SanctuaryError == .unreachable, await rule.isHeldBack() {
                throw SanctuaryError.wifiRequired
            }
            throw error
        }
    }

    public func discard(_ copy: URL) {
        localFiles.remove(copy)
    }
}
