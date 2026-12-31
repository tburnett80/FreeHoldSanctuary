import Foundation

/// What the server's items have to do with the photo library on this device.
public protocol PhotoDeviceManager: Sendable {
    func presence(of items: [BackedUpItem]) async throws -> DevicePresence
    /// A small picture of an item: one kept earlier, one made on the device, or the one the server has. Nil when there
    /// is none to be had.
    func thumbnail(of item: BackedUpItem, onDeviceAs id: String?) async -> Data?
    /// Says which months are open, so their pictures are kept.
    func show(months: Set<String>)
    /// Reads the originals of these items again and asks the server what it holds now. Removes nothing.
    func planRemoval(of items: [BackedUpItem]) async throws -> RemovalPlan
    /// Removes what the plan says, leaving out anything that no longer holds. Returns how many were removed.
    func remove(_ plan: RemovalPlan) async throws -> Int
}

public struct DefaultPhotoDeviceManager: PhotoDeviceManager {
    private let accessTokens: any AccessTokenEngine
    private let checksums: any ChecksumEngine
    private let remoteFiles: any RemoteFileAccessor
    private let localFiles: any LocalFileAccessor
    private let photos: any PhotoLibraryAccessor
    private let cache: any ChecksumCacheAccessor
    private let thumbnails: any ThumbnailCacheAccessor
    private let rule: any NetworkRuleEngine
    private let vaults: any VaultEngine
    private let library: any LibraryEngine

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor, photos: any PhotoLibraryAccessor, cache: any ChecksumCacheAccessor,
        thumbnails: any ThumbnailCacheAccessor, rule: any NetworkRuleEngine, vaults: any VaultEngine,
        library: any LibraryEngine
    ) {
        self.library = library
        self.vaults = vaults
        self.rule = rule
        self.accessTokens = accessTokens
        self.checksums = checksums
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
        self.photos = photos
        self.cache = cache
        self.thumbnails = thumbnails
    }

    public func presence(of items: [BackedUpItem]) async throws -> DevicePresence {
        guard [.limited, .full].contains(photos.access()) else {
            return DevicePresence(isKnown: false)
        }
        let originals = try cache.load()
        var held: [FileChecksum: String] = [:]
        var presence = DevicePresence()
        for photo in try await photos.items() {
            for resource in photo.resources {
                if let checksum = originals[photo.key(of: resource)] {
                    held[checksum] = photo.id
                } else {
                    presence.unchecked += 1
                }
            }
        }
        let vault = try vaults.current()
        held = Dictionary(held.map { (vault.mark($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        for item in items {
            // By the originals: an edit made or undone since does not make it another item.
            let originals = item.originals
            let ids = originals.compactMap { held[vault.mark(of: $0)] }
            if ids.count == originals.count, let id = ids.first {
                presence.onDevice[item.id] = id
            }
        }
        return presence
    }

    public func thumbnail(of item: BackedUpItem, onDeviceAs id: String?) async -> Data? {
        guard let first = item.files.first, let vault = try? vaults.current() else { return nil }
        // The picture of the edited version, when there is one.
        for file in [item.edit(of: first), first].compactMap({ $0 }) {
            let checksum = vault.mark(of: file)
            if let kept = thumbnails.load(checksum) {
                return kept
            }
            var picture: Data? = nil
            if let id {
                picture = await photos.thumbnail(ofItem: id)
                // A picture of an edited item is shown, but never kept as the original's.
                if let picture, file.editOf == nil,
                    (try? await photos.items(ids: [id]))?.first?.hasAdjustments == true {
                    return picture
                }
            }
            // "Wi-Fi only" holds here too: the request does not go over mobile data.
            if picture == nil, file.hasThumbnail == true, let access = try? await accessTokens.access() {
                let stored = try? await remoteFiles.thumbnail(
                    of: file.id, on: access.server, accessToken: access.accessToken,
                    unmeteredOnly: rule.isUnmeteredOnly())
                picture = stored.flatMap { try? vault.openThumbnail($0, of: file) }
            }
            if let picture {
                thumbnails.save(picture, for: checksum, month: item.month)
                return picture
            }
        }
        return nil
    }

    public func show(months: Set<String>) {
        thumbnails.show(months)
    }

    public func planRemoval(of items: [BackedUpItem]) async throws -> RemovalPlan {
        guard [.limited, .full].contains(await photos.requestAccess()) else {
            throw SanctuaryError.photoAccessDenied
        }
        let vault = try vaults.current()
        let wanted = Set(items.flatMap(\.files).map(vault.mark(of:)))
        let originals = try cache.load()
        // Only originals known to be among those asked for. Each is read again below.
        let matching = try await photos.items().filter { photo in
            photo.resources.contains { originals[photo.key(of: $0)].map { wanted.contains(vault.mark($0)) } == true }
        }
        let onServer = try await checksumsOnServer()

        var plan = RemovalPlan()
        for photo in matching {
            try Task.checkCancellation()
            if photo.hasUnsavedParts {
                plan.edited += 1
                continue
            }
            do {
                var read: [FileChecksum] = []
                for resource in photo.resources {
                    read.append(try await checksum(of: resource, in: photo))
                }
                if read.allSatisfy({ onServer.contains(vault.mark($0)) }) {
                    plan.candidates.append(.init(id: photo.id, changedAt: photo.changedAt, checksums: read))
                } else {
                    plan.notBackedUp += 1
                }
            } catch SanctuaryError.photoUnavailable {
                plan.unreadable += 1
            }
        }
        return plan
    }

    public func remove(_ plan: RemovalPlan) async throws -> Int {
        // The user may have taken a while to decide, so both sides are looked at again.
        let onServer = try await checksumsOnServer()
        let vault = try vaults.current()
        // Only the planned ones. Listing the whole library is slow when there are thousands.
        let planned = try await photos.items(ids: plan.candidates.map(\.id))
        let now = Dictionary(planned.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let still = plan.candidates.filter { candidate in
            guard let photo = now[candidate.id] else { return false }
            return photo.changedAt == candidate.changedAt && !photo.hasUnsavedParts
                && photo.resources.count == candidate.checksums.count
                && candidate.checksums.allSatisfy { onServer.contains(vault.mark($0)) }
        }
        guard !still.isEmpty else { return 0 }
        // While they are still here to take a picture of.
        for candidate in still {
            // The picture is of the item as it looks now, so of its edited version when it has one.
            let shown = now[candidate.id]?.resources.firstIndex { $0.kind.original != nil } ?? 0
            guard candidate.checksums.indices.contains(shown) else { continue }
            let first = vault.mark(candidate.checksums[shown])
            guard thumbnails.load(first) == nil,
                let picture = await photos.thumbnail(ofItem: candidate.id)
            else { continue }
            thumbnails.save(picture, for: first, month: ServerDate.month(of: now[candidate.id]?.takenAt))
        }
        try await photos.remove(ids: still.map(\.id))
        return still.count
    }

    private func checksum(of resource: PhotoResource, in photo: PhotoItem) async throws -> FileChecksum {
        let copy = try localFiles.newFile()
        defer { localFiles.remove(copy) }
        try await photos.export(resource, ofItem: photo.id, to: copy)
        return try await checksums.checksum(of: copy)
    }

    /// What the server holds now. What is in Recently deleted does not count.
    private func checksumsOnServer() async throws -> Set<FileChecksum> {
        let vault = try vaults.current()
        try await library.update()
        return Set(try await library.shortFiles().filter { $0.deletedAt == nil }.map(vault.mark(of:)))
    }
}
