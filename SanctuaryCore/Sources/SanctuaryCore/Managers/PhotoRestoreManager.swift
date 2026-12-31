import Foundation

public protocol PhotoRestoreManager: Sendable {
    /// Puts items back into the photo library, passing over those still on the device. An item is added only when
    /// every file of it is identical to what was uploaded. `report` gets the number of items dealt with.
    func restore(_ items: [BackedUpItem], report: @escaping @Sendable (Int) -> Void) async throws -> RestoreResult
}

public struct DefaultPhotoRestoreManager: PhotoRestoreManager {
    private let accessTokens: any AccessTokenEngine
    private let checksums: any ChecksumEngine
    private let remoteFiles: any RemoteFileAccessor
    private let localFiles: any LocalFileAccessor
    private let photos: any PhotoLibraryAccessor
    private let cache: any ChecksumCacheAccessor
    private let retries: any RetryEngine
    private let rule: any NetworkRuleEngine
    private let vaults: any VaultEngine

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor, photos: any PhotoLibraryAccessor, cache: any ChecksumCacheAccessor,
        retries: any RetryEngine, rule: any NetworkRuleEngine, vaults: any VaultEngine
    ) {
        self.vaults = vaults
        self.rule = rule
        self.accessTokens = accessTokens
        self.checksums = checksums
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
        self.photos = photos
        self.cache = cache
        self.retries = retries
    }

    public func restore(_ items: [BackedUpItem], report: @escaping @Sendable (Int) -> Void) async throws
        -> RestoreResult
    {
        guard [.limited, .full].contains(await photos.requestAccess()) else {
            throw SanctuaryError.photoAccessDenied
        }
        let onDevice = try await checksumsOnDevice()
        let vault = try vaults.current()
        var result = RestoreResult()
        for (done, item) in items.enumerated() {
            try Task.checkCancellation()
            if !item.originals.allSatisfy(\.isMedia) {
                result.notMedia += 1
            } else if item.originals.allSatisfy({ onDevice.contains(vault.mark(of: $0)) }) {
                result.alreadyOnDevice += 1
            } else {
                guard await !rule.isHeldBack() else {
                    throw SanctuaryError.wifiRequired
                }
                do {
                    try await restore(item, vault)
                    result.restored += 1
                } catch let error as SanctuaryError where Self.concernsOnlyThisItem(error) {
                    result.failed += 1
                }
            }
            report(done + 1)
        }
        return result
    }

    private func restore(_ item: BackedUpItem, _ vault: Vault) async throws {
        var resources: [RestoredResource] = []
        var copies: [URL] = []
        defer { copies.forEach(localFiles.remove) }

        let originals = item.originals
        var wanted: [(file: RemoteFile, kind: PhotoResource.Kind)] = originals.map { file in
            (file, !file.isVideo ? .photo : originals.contains { !$0.isVideo } ? .pairedVideo : .video)
        }
        // The newest edit of each goes in with it, so the item can be reverted to the original.
        wanted += wanted.compactMap { original in
            item.edit(of: original.file).map { edit in
                switch original.kind {
                case .video: (edit, .editedVideo)
                case .pairedVideo: (edit, .editedPairedVideo)
                default: (edit, .editedPhoto)
                }
            }
        }
        for (file, kind) in wanted {
            // A new file for each try, as one that failed may have left part of its own.
            let copy = try await retries.perform(onWait: { _ in }) {
                let copy = try localFiles.newFile()
                do {
                    let access = try await accessTokens.access()
                    try await remoteFiles.download(
                        id: file.id, from: access.server, accessToken: access.accessToken, to: copy,
                        unmeteredOnly: rule.isUnmeteredOnly())
                    let received = try await checksums.checksum(of: copy)
                    guard received == Self.checksum(of: file) else {
                        throw SanctuaryError.downloadDamaged
                    }
                } catch {
                    localFiles.remove(copy)
                    // The connection may have changed on the way, and then trying again here is of no use.
                    if error as? SanctuaryError == .unreachable, await rule.isHeldBack() {
                        throw SanctuaryError.wifiRequired
                    }
                    throw error
                }
                return copy
            }
            copies.append(copy)
            let original = try vault.open(copy, of: file)
            copies.append(original)
            let named = try localFiles.rename(original, to: file.name)
            resources.append(RestoredResource(kind: kind, url: named, name: file.name))
        }
        if let id = try await photos.add(resources, takenAt: item.takenAt) {
            await remember(resources, restoredAs: id)
        }
    }

    /// The files added were checked against their checksums, so the new originals are known without reading them.
    /// The item is back either way, and a backup reads it if this fails. Removing it reads it again regardless.
    private func remember(_ resources: [RestoredResource], restoredAs id: String) async {
        guard let added = try? await photos.items(ids: [id]).first else { return }
        for resource in added.resources {
            // Of the file added, which an encrypted file's record does not give.
            if let restored = resources.first(where: { $0.kind == resource.kind })?.url,
                let checksum = try? await checksums.checksum(of: restored)
            {
                try? cache.save(checksum, for: added.key(of: resource))
            }
        }
    }

    /// Checksums of the originals that are on the device now, as far as they have been read.
    private func checksumsOnDevice() async throws -> Set<FileChecksum> {
        let vault = try vaults.current()
        let originals = try cache.load()
        var present: Set<FileChecksum> = []
        for item in try await photos.items() {
            for resource in item.resources {
                if let checksum = originals[item.key(of: resource)] {
                    present.insert(vault.mark(checksum))
                }
            }
        }
        return present
    }

    private static func checksum(of file: RemoteFile) -> FileChecksum {
        FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256)
    }

    private static func concernsOnlyThisItem(_ error: SanctuaryError) -> Bool {
        switch error {
        case .downloadDamaged, .decryptionFailed, .fileNotFound, .photoUnavailable: true
        default: false
        }
    }
}
