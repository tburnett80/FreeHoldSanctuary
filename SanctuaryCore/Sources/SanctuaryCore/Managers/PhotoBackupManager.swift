import Foundation

public protocol PhotoBackupManager: Sendable {
    /// Sends every photo and video that the server does not have, newest first. Cancel the task to pause. Items that
    /// fail are counted and passed over. An error means that no further item could be sent either.
    /// Files the server refused before are left alone unless `retryRefused`.
    func run(
        _ settings: BackupSettings, retryRefused: Bool, report: @escaping @Sendable (BackupEvent) -> Void
    ) async throws -> BackupOutcome
    /// Moves an item on the server to Recently deleted. One that is still on the device stays there and is not
    /// backed up again, unless it is recovered.
    func remove(_ item: BackedUpItem) async throws
    /// What is in Recently deleted, newest first.
    func deleted() async throws -> [BackedUpItem]
    /// Takes an item out of Recently deleted.
    func recover(_ item: BackedUpItem) async throws
    /// Erases an item in Recently deleted for good.
    func erase(_ item: BackedUpItem) async throws
    /// Erases everything in Recently deleted.
    func emptyDeleted() async throws
}

public struct DefaultPhotoBackupManager: PhotoBackupManager {
    private let accessTokens: any AccessTokenEngine
    private let checksums: any ChecksumEngine
    private let remoteFiles: any RemoteFileAccessor
    private let localFiles: any LocalFileAccessor
    private let photos: any PhotoLibraryAccessor
    private let cache: any ChecksumCacheAccessor
    /// What the user deleted from the server.
    private let excluded: any ChecksumCacheAccessor
    /// Files too large for the server, so they are not sent again and again.
    private let refused: any ChecksumCacheAccessor
    private let uploader: any UploadEngine
    private let uploadIds: any UploadIdAccessor
    private let thumbnails: any ThumbnailCacheAccessor
    private let network: any NetworkAccessor
    private let retries: any RetryEngine
    private let sharer: any ThumbnailEngine
    private let vaults: any VaultEngine
    private let library: any LibraryEngine

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor, photos: any PhotoLibraryAccessor, cache: any ChecksumCacheAccessor,
        excluded: any ChecksumCacheAccessor, refused: any ChecksumCacheAccessor,
        thumbnails: any ThumbnailCacheAccessor, network: any NetworkAccessor, retries: any RetryEngine,
        uploader: any UploadEngine, uploadIds: any UploadIdAccessor, sharer: any ThumbnailEngine,
        vaults: any VaultEngine, library: any LibraryEngine
    ) {
        self.library = library
        self.vaults = vaults
        self.sharer = sharer
        self.accessTokens = accessTokens
        self.checksums = checksums
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
        self.photos = photos
        self.cache = cache
        self.excluded = excluded
        self.refused = refused
        self.uploader = uploader
        self.uploadIds = uploadIds
        self.thumbnails = thumbnails
        self.network = network
        self.retries = retries
    }

    /// What the run knows about the server and the originals.
    private struct Known {
        var onServer: [FileChecksum: RemoteFile]
        var originals: [String: FileChecksum]
        var excluded: Set<FileChecksum>
        /// The files in Recently deleted.
        var binned: Set<UUID>
        /// The ID each upload was last started under.
        var started: [FileChecksum: UUID]
        let vault: Vault

        /// The server's file with the content of this original.
        subscript(original checksum: FileChecksum) -> RemoteFile? {
            get { onServer[vault.mark(checksum)] }
            set { onServer[vault.mark(checksum)] = newValue }
        }
    }

    /// Items in a row that the server fails on before the run gives up: then it is the server, not the items.
    private static let serverFailuresInARow = 3

    public func run(
        _ settings: BackupSettings, retryRefused: Bool, report: @escaping @Sendable (BackupEvent) -> Void
    ) async throws -> BackupOutcome {
        guard [.limited, .full].contains(photos.access()) else {
            throw SanctuaryError.photoAccessDenied
        }
        // Said at once, rather than after trying for a server that mobile data does not reach.
        if settings.wifiOnly, await network.isExpensive() {
            return .waitingForWiFi
        }
        let vault = try vaults.current()
        let waiting: @Sendable (Int) -> Void = { report(.waiting(seconds: $0)) }
        // Nothing is sent unless the list is up to date with the server's.
        try await retries.perform(onWait: waiting) { _ = try await library.update() }
        let listed = try await library.shortFiles()
        let live = listed.filter { $0.deletedAt == nil }
        let binned = listed.filter { $0.deletedAt != nil }
        let onServer = Dictionary(
            live.map { (vault.mark(of: $0), $0) }, uniquingKeysWith: { _, last in last })
        // What is in Recently deleted is not sent again, which holds after a reinstall too. What this installation
        // deleted stays that way once erased. Something recovered is on the server, so neither applies to it.
        // An edited version the server put there for a newer one is not one the user deleted.
        let deleted = binned.filter { $0.editOf == nil }.map(vault.mark(of:))
        // Kept as the originals' checksums. Older entries are marks already.
        let removed = Array(try excluded.load().values)
        var known = Known(
            onServer: onServer, originals: try cache.load(),
            excluded: Set(removed).union(removed.map(vault.mark)).union(deleted).subtracting(onServer.keys),
            binned: Set(binned.map(\.id)), started: try uploadIds.load(), vault: vault)
        let refused = retryRefused ? [:] : try refused.load()
        let onDevice = try await photos.items()
        let items = onDevice
            .filter { settings.includesVideos || !$0.isVideo }
            // Deleted from the server by the user, so not part of what is to be backed up.
            .filter { item in
                !item.resources.filter { $0.kind.original == nil }.allSatisfy {
                    known.originals[item.key(of: $0)].map { known.excluded.contains(vault.mark($0)) } == true
                }
            }
            .sorted { ($0.takenAt ?? .distantPast) > ($1.takenAt ?? .distantPast) }

        var pending: [PhotoItem] = []
        let entries = items.map { item in
            var state = BackupEntry.State.waiting
            if item.resources.allSatisfy({ known.originals[item.key(of: $0)].flatMap { known[original: $0] } != nil }) {
                state = .backedUp
            } else if item.resources.contains(where: { refused[item.key(of: $0)] != nil }) {
                state = .failed(.fileTooLarge(limitBytes: nil))
            } else {
                pending.append(item)
            }
            return BackupEntry(
                id: item.id, name: item.resources[0].name, isVideo: item.isVideo, takenAt: item.takenAt, state: state)
        }
        report(.planned(entries))

        var serverFailures = 0
        for item in pending {
            try Task.checkCancellation()
            if settings.wifiOnly, await network.isExpensive() {
                return .waitingForWiFi
            }
            report(.changed(id: item.id, .uploading))
            do {
                try await backUp(item, settings, &known, report)
                report(.changed(id: item.id, .backedUp))
                serverFailures = 0
            } catch let error as SanctuaryError where Self.concernsOnlyThisItem(error) {
                report(.changed(id: item.id, .failed(error)))
                if case .serverFailed = error {
                    serverFailures += 1
                    if serverFailures == Self.serverFailuresInARow {
                        throw error
                    }
                }
            }
        }
        try await removeUndoneEdits(of: items, among: onDevice, live: live, &known)
        try await shareMissingThumbnails(of: items, settings, known)
        return .finished
    }

    /// Moves to Recently deleted the edited versions of items whose edit was undone here. Only for an item that is
    /// here and shown unedited, and only a version this device has seen on that very item, so one made elsewhere stays.
    private func removeUndoneEdits(
        of items: [PhotoItem], among library: [PhotoItem], live: [RemoteFile], _ known: inout Known
    ) async throws {
        let edits = Dictionary(grouping: live.filter { $0.editOf != nil }, by: { $0.editOf! })
        guard !edits.isEmpty else { return }
        // Every edited version each item has had, going by what was read from it before.
        var had: [String: Set<FileChecksum>] = [:]
        for (key, checksum) in known.originals {
            if let part = PhotoItem.parts(ofKey: key), part.kind.original != nil {
                had[part.id, default: []].insert(known.vault.mark(checksum))
            }
        }
        // What some item still holds, such as a copy of the one that was reverted.
        var held: Set<FileChecksum> = []
        for item in library {
            for resource in item.resources where resource.kind.original != nil {
                if let checksum = known.originals[item.key(of: resource)] {
                    held.insert(known.vault.mark(checksum))
                }
            }
        }
        for item in items where !item.hasAdjustments && !item.hasUnsavedParts {
            guard let seen = had[item.id], item.resources.allSatisfy({ $0.kind.original == nil }) else { continue }
            for resource in item.resources {
                guard let checksum = known.originals[item.key(of: resource)], let stored = known[original: checksum]
                else { continue }
                let undone = (edits[stored.id] ?? []).filter {
                    let mark = known.vault.mark(of: $0)
                    return seen.contains(mark) && !held.contains(mark)
                }
                guard !undone.isEmpty else { continue }
                try Task.checkCancellation()
                // The original's picture may have been taken while it was edited. Done first, so that a run cut
                // short does it again.
                if let picture = await photos.thumbnail(ofItem: item.id) {
                    thumbnails.save(
                        picture, for: known.vault.mark(checksum), month: ServerDate.month(of: item.takenAt))
                    if stored.hasThumbnail == true {
                        let access = try await accessTokens.access()
                        try await remoteFiles.deleteThumbnail(
                            of: stored.id, on: access.server, accessToken: access.accessToken)
                        known.onServer[known.vault.mark(checksum)]?.hasThumbnail = false
                    }
                }
                for edit in undone {
                    let access = try await accessTokens.access()
                    try await remoteFiles.delete(id: edit.id, from: access.server, accessToken: access.accessToken)
                    // No longer a file to give a picture to.
                    known.onServer[known.vault.mark(of: edit)] = nil
                }
            }
        }
    }

    /// For files backed up before the server kept thumbnails, or whose thumbnail did not get through.
    private func shareMissingThumbnails(of items: [PhotoItem], _ settings: BackupSettings, _ known: Known) async throws {
        var ids: [FileChecksum: String] = [:]
        for item in items {
            for resource in item.resources {
                if let checksum = known.originals[item.key(of: resource)] {
                    ids[known.vault.mark(checksum)] = item.id
                }
            }
        }
        for (checksum, file) in known.onServer where file.hasThumbnail == false {
            try Task.checkCancellation()
            if settings.wifiOnly, await network.isExpensive() {
                return
            }
            // The next run tries again, rather than this one going through them all in vain.
            guard let access = try? await accessTokens.access(),
                await sharer.share(file, ofItem: ids[checksum], to: access, unmeteredOnly: settings.wifiOnly)
            else { return }
        }
    }

    public func remove(_ item: BackedUpItem) async throws {
        // All noted first, so a failure part way never sends back what the user wanted gone. For a Live Photo that
        // covers the half not yet deleted too.
        let vault = try vaults.current()
        for file in item.files {
            // The original's own checksum, so this still holds after the key is changed.
            let original = file.original
                ?? (file.contentTag == nil ? FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256) : nil)
            try excluded.save(original ?? vault.mark(of: file), for: file.id.uuidString)
        }
        for file in item.files {
            let access = try await accessTokens.access()
            try await remoteFiles.delete(id: file.id, from: access.server, accessToken: access.accessToken)
        }
    }

    public func deleted() async throws -> [BackedUpItem] {
        BackedUpItem.grouping(try await files(remoteFiles.listDeleted))
    }

    public func recover(_ item: BackedUpItem) async throws {
        for file in item.files {
            let access = try await accessTokens.access()
            try await remoteFiles.restore(id: file.id, on: access.server, accessToken: access.accessToken)
        }
    }

    public func erase(_ item: BackedUpItem) async throws {
        for file in item.files {
            let access = try await accessTokens.access()
            try await remoteFiles.erase(id: file.id, from: access.server, accessToken: access.accessToken)
        }
    }

    public func emptyDeleted() async throws {
        let access = try await accessTokens.access()
        try await remoteFiles.emptyDeleted(on: access.server, accessToken: access.accessToken)
    }

    private func backUp(
        _ item: PhotoItem, _ settings: BackupSettings, _ known: inout Known,
        _ report: @escaping @Sendable (BackupEvent) -> Void
    ) async throws {
        // A part that is already there says which group the others belong to.
        var group = item.resources
            .compactMap { known.originals[item.key(of: $0)].flatMap { known[original: $0]?.groupID } }
            .first
        let waiting: @Sendable (Int) -> Void = { report(.waiting(seconds: $0)) }

        // Originals first, as an edited version names the file it is the edit of.
        let ordered = item.resources.filter { $0.kind.original == nil }
            + item.resources.filter { $0.kind.original != nil }
        let originalCount = item.resources.count { $0.kind.original == nil }
        for resource in ordered {
            let key = item.key(of: resource)
            var editOf: UUID?
            if let kind = resource.kind.original {
                // Without its original on the server, such as one the user deleted there, an edit is not sent.
                guard let source = item.resources.first(where: { $0.kind == kind }),
                    let checksum = known.originals[item.key(of: source)], let stored = known[original: checksum]
                else { continue }
                editOf = stored.id
            }
            if let checksum = known.originals[key], let stored = known[original: checksum] {
                group = group ?? stored.groupID
                continue
            }

            try Task.checkCancellation()
            // A new file for each try, as one that failed may have left part of its own.
            let copy = try await retries.perform(onWait: waiting) {
                let copy = try localFiles.newFile()
                do {
                    try await photos.export(resource, ofItem: item.id, to: copy)
                } catch {
                    localFiles.remove(copy)
                    throw error
                }
                return copy
            }
            defer { localFiles.remove(copy) }

            let checksum = try await checksums.checksum(of: copy)
            try cache.save(checksum, for: key)
            known.originals[key] = checksum
            // Photos draws an edited item as edited, which is no picture of the original.
            if resource.kind.original != nil || !item.hasAdjustments {
                await keepThumbnail(of: item, as: checksum)
            }
            if let stored = known[original: checksum] {
                group = group ?? stored.groupID
                continue
            }
            if editOf == nil, known.excluded.contains(known.vault.mark(checksum)) {
                continue
            }

            if originalCount > 1 {
                group = group ?? UUID()
            }
            // The same ID on every try, also after the app was closed, so the server never stores it twice and
            // can continue where it stopped.
            // Looked up again, because "+" may have sent it since this run started.
            var started = try known.started[checksum] ?? uploadIds.load()[checksum]
            // An edit made again as it was before must not be taken for the one in Recently deleted.
            if editOf != nil, let earlier = started, known.binned.contains(earlier) {
                started = nil
            }
            var resuming = started != nil
            let id = try started ?? newUploadId(for: checksum, &known)
            var file = FileToUpload(
                id: id, url: copy, name: resource.name, contentType: resource.contentType, takenAt: item.takenAt,
                groupID: group, unmeteredOnly: settings.wifiOnly)
            file.editOf = editOf
            let sealed = try known.vault.seal(file, checksum: checksum)
            defer {
                if sealed.isCopy {
                    localFiles.remove(sealed.file.url)
                }
            }
            file = sealed.file
            do {
                known[original: checksum] = try await retries.perform(onWait: waiting) {
                    // Each time, because a long run outlasts a token.
                    let access = try await accessTokens.access()
                    let resume = resuming
                    resuming = true
                    do {
                        let stored = try await uploader.upload(
                            file, checksum: sealed.checksum, to: access, resuming: resume
                        ) { report(.progress($0)) }
                        guard stored.id == file.id, stored.sha256 == sealed.checksum.sha256,
                            stored.sizeBytes == sealed.checksum.sizeBytes
                        else {
                            throw SanctuaryError.uploadDamaged
                        }
                        return stored
                    } catch SanctuaryError.uploadDamaged {
                        // The ID may be taken by other content, so the next try uses another.
                        file = file.withID(try newUploadId(for: checksum, &known))
                        resuming = false
                        throw SanctuaryError.uploadDamaged
                    }
                }
            } catch let error as SanctuaryError {
                if case .fileTooLarge = error {
                    try refused.save(checksum, for: key)
                }
                throw error
            }
            // So that a run cut short, and the Library, know of it before the next update.
            if let stored = known[original: checksum] {
                try? await library.add(stored)
            }
            if let stored = known[original: checksum], let access = try? await accessTokens.access(),
                await sharer.share(stored, ofItem: item.id, to: access, unmeteredOnly: settings.wifiOnly)
            {
                // Not to be sent a second time at the end of the run.
                known.onServer[known.vault.mark(checksum)]?.hasThumbnail = true
            }
        }
    }

    private func newUploadId(for checksum: FileChecksum, _ known: inout Known) throws -> UUID {
        let id = UUID()
        try uploadIds.save(id, for: checksum)
        known.started[checksum] = id
        return id
    }

    /// Kept so the item still has a picture once it is gone from the device. It is only a nicety.
    private func keepThumbnail(of item: PhotoItem, as checksum: FileChecksum) async {
        guard thumbnails.load(checksum) == nil, let data = await photos.thumbnail(ofItem: item.id) else { return }
        thumbnails.save(data, for: checksum, month: ServerDate.month(of: item.takenAt))
    }

    /// Every page of one of the server's lists.
    private func files(
        _ list: (UUID?, URL, String) async throws -> RemoteFilePage
    ) async throws -> [RemoteFile] {
        let access = try await accessTokens.access()
        var files: [RemoteFile] = []
        var after: UUID?
        let vault = try vaults.current()
        repeat {
            let page = try await list(after, access.server, access.accessToken)
            files += page.files.map(vault.reveal)
            after = page.files.isEmpty ? nil : page.next
        } while after != nil
        return files
    }

    private static func checksum(of file: RemoteFile) -> FileChecksum {
        FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256)
    }

    private static func concernsOnlyThisItem(_ error: SanctuaryError) -> Bool {
        switch error {
        case .fileTooLarge, .uploadDamaged, .photoUnavailable: true
        case .uploadInProgress, .uploadOffsetMismatch: true
        case .serverFailed: true
        default: false
        }
    }
}
