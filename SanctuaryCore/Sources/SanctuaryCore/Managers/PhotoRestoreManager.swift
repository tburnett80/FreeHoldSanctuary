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

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor, photos: any PhotoLibraryAccessor, cache: any ChecksumCacheAccessor,
        retries: any RetryEngine, rule: any NetworkRuleEngine
    ) {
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
        var result = RestoreResult()
        for (done, item) in items.enumerated() {
            try Task.checkCancellation()
            if item.files.allSatisfy({ onDevice.contains(Self.checksum(of: $0)) }) {
                result.alreadyOnDevice += 1
            } else {
                guard await !rule.isHeldBack() else {
                    throw SanctuaryError.wifiRequired
                }
                do {
                    try await restore(item)
                    result.restored += 1
                } catch let error as SanctuaryError where Self.concernsOnlyThisItem(error) {
                    result.failed += 1
                }
            }
            report(done + 1)
        }
        return result
    }

    private func restore(_ item: BackedUpItem) async throws {
        var resources: [RestoredResource] = []
        var copies: [URL] = []
        defer { copies.forEach(localFiles.remove) }

        for file in item.files {
            // A new file for each try, as one that failed may have left part of its own.
            let copy = try await retries.perform(onWait: { _ in }) {
                let copy = try localFiles.newFile()
                do {
                    let access = try await accessTokens.access()
                    try await remoteFiles.download(
                        id: file.id, from: access.server, accessToken: access.accessToken, to: copy,
                        unmeteredOnly: rule.isUnmeteredOnly())
                    guard try await checksums.checksum(of: copy) == Self.checksum(of: file) else {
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
            let named = try localFiles.rename(copy, to: file.name)
            let kind: PhotoResource.Kind =
                !file.isVideo ? .photo : item.files.contains { !$0.isVideo } ? .pairedVideo : .video
            resources.append(RestoredResource(kind: kind, url: named, name: file.name))
        }
        if let id = try await photos.add(resources, takenAt: item.takenAt) {
            await remember(item, restoredAs: id)
        }
    }

    /// The files added were checked against their checksums, so the new originals are known without reading them.
    /// The item is back either way, and a backup reads it if this fails. Removing it reads it again regardless.
    private func remember(_ item: BackedUpItem, restoredAs id: String) async {
        guard let added = try? await photos.items(ids: [id]).first else { return }
        for resource in added.resources {
            let file = item.files.count == 1
                ? item.files.first
                : item.files.first { $0.isVideo == (resource.kind != .photo) }
            if let file {
                try? cache.save(Self.checksum(of: file), for: added.key(of: resource))
            }
        }
    }

    /// Checksums of the originals that are on the device now, as far as they have been read.
    private func checksumsOnDevice() async throws -> Set<FileChecksum> {
        let originals = try cache.load()
        var present: Set<FileChecksum> = []
        for item in try await photos.items() {
            for resource in item.resources {
                if let checksum = originals[item.key(of: resource)] {
                    present.insert(checksum)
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
        case .downloadDamaged, .fileNotFound, .photoUnavailable: true
        default: false
        }
    }
}
