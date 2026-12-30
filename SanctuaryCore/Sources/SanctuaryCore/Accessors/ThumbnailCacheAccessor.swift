import Foundation

/// Small pictures of originals, kept on the device and found by the original's checksum.
public protocol ThumbnailCacheAccessor: Sendable {
    func load(_ checksum: FileChecksum) -> Data?
    /// A picture that cannot be saved is made again another time.
    func save(_ picture: Data, for checksum: FileChecksum)
}

public struct DiskThumbnailCacheAccessor: ThumbnailCacheAccessor {
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func load(_ checksum: FileChecksum) -> Data? {
        try? Data(contentsOf: file(checksum))
    }

    public func save(_ picture: Data, for checksum: FileChecksum) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? picture.write(to: file(checksum), options: .atomic)
    }

    private func file(_ checksum: FileChecksum) -> URL {
        folder.appending(path: checksum.sha256.map { String(format: "%02x", $0) }.joined())
    }
}
