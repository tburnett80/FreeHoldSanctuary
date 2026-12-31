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
    private let vaults: any VaultEngine

    public init(
        cache: any ThumbnailCacheAccessor, photos: any PhotoLibraryAccessor, remoteFiles: any RemoteFileAccessor,
        makeSha256: @escaping MakeSha256, vaults: any VaultEngine
    ) {
        self.vaults = vaults
        self.cache = cache
        self.photos = photos
        self.remoteFiles = remoteFiles
        self.makeSha256 = makeSha256
    }

    @discardableResult
    public func share(_ file: RemoteFile, ofItem id: String?, to access: Access, unmeteredOnly: Bool) async -> Bool {
        // Nil is a server that cannot keep them.
        guard file.hasThumbnail == false else { return true }
        guard let vault = try? vaults.current() else { return false }
        let checksum = vault.mark(of: file)
        var picture = cache.load(checksum)
        if picture == nil, let id, await shows(file, ofItem: id), let made = await photos.thumbnail(ofItem: id) {
            cache.save(made, for: checksum, month: file.takenMonth)
            picture = made
        }
        guard let picture else { return true }
        // Encrypted like the file itself, or not sent at all.
        guard let sealed = try? vault.sealThumbnail(picture, of: file) else { return false }
        guard sealed.content.count <= Self.maxBytes else { return true }
        var hasher = makeSha256()
        hasher.update(sealed.content)
        do {
            try await remoteFiles.uploadThumbnail(
                sealed, sha256: hasher.digest(), of: file.id, on: access.server, accessToken: access.accessToken,
                unmeteredOnly: unmeteredOnly)
            return true
        } catch {
            return false
        }
    }

    /// Whether Photos draws the item as this file is. An original under an edit is not drawn that way.
    private func shows(_ file: RemoteFile, ofItem id: String) async -> Bool {
        if file.editOf != nil { return true }
        return (try? await photos.items(ids: [id]))?.first?.hasAdjustments != true
    }
}
