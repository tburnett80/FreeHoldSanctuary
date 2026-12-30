import Foundation

/// Gives the server the small pictures made on this device, so they outlast it.
public protocol ThumbnailEngine: Sendable {
    /// Sends a stored file's picture, when the server has none and one can be had: kept earlier, or made from the item
    /// in Photos. It is only a nicety, so nothing is thrown. False when the server did not take it.
    @discardableResult
    func share(_ file: RemoteFile, ofItem id: String?, to access: Access, unmeteredOnly: Bool) async -> Bool
}

public struct DefaultThumbnailEngine: ThumbnailEngine {
    /// The most a server takes.
    static let maxBytes = 256 * 1024

    private let cache: any ThumbnailCacheAccessor
    private let photos: any PhotoLibraryAccessor
    private let remoteFiles: any RemoteFileAccessor
    private let makeSha256: MakeSha256

    public init(
        cache: any ThumbnailCacheAccessor, photos: any PhotoLibraryAccessor, remoteFiles: any RemoteFileAccessor,
        makeSha256: @escaping MakeSha256
    ) {
        self.cache = cache
        self.photos = photos
        self.remoteFiles = remoteFiles
        self.makeSha256 = makeSha256
    }

    @discardableResult
    public func share(_ file: RemoteFile, ofItem id: String?, to access: Access, unmeteredOnly: Bool) async -> Bool {
        // Nil is a server that cannot keep them.
        guard file.hasThumbnail == false else { return true }
        let checksum = FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256)
        var picture = cache.load(checksum)
        if picture == nil, let id, let made = await photos.thumbnail(ofItem: id) {
            cache.save(made, for: checksum)
            picture = made
        }
        guard let picture, picture.count <= Self.maxBytes else { return true }
        var hasher = makeSha256()
        hasher.update(picture)
        do {
            try await remoteFiles.uploadThumbnail(
                picture, sha256: hasher.digest(), of: file.id, on: access.server, accessToken: access.accessToken,
                unmeteredOnly: unmeteredOnly)
            return true
        } catch {
            return false
        }
    }
}
