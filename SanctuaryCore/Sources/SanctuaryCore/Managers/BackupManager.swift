import Foundation

public protocol BackupManager: Sendable {
    /// The user's files on the server, newest first.
    func files() async throws -> [RemoteFile]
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

    public init(
        accessTokens: any AccessTokenEngine, checksums: any ChecksumEngine, remoteFiles: any RemoteFileAccessor,
        localFiles: any LocalFileAccessor
    ) {
        self.accessTokens = accessTokens
        self.checksums = checksums
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
    }

    public func files() async throws -> [RemoteFile] {
        let access = try await accessTokens.access()
        var files: [RemoteFile] = []
        var after: UUID?
        repeat {
            let page = try await remoteFiles.list(after: after, on: access.server, accessToken: access.accessToken)
            files += page.files
            // An empty page cannot lead anywhere, so never ask for another after it.
            after = page.files.isEmpty ? nil : page.next
        } while after != nil
        return files.reversed()
    }

    public func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws
        -> RemoteFile
    {
        let checksum = try await checksums.checksum(of: file.url)
        // Only now, because a large file takes a while to read and the token may expire meanwhile.
        let access = try await accessTokens.access()
        let stored = try await remoteFiles.upload(
            file, checksum: checksum, to: access.server, accessToken: access.accessToken, progress: progress)
        // The local copy may be the only other one, so trust nothing but the server's own record of it.
        guard stored.id == file.id, stored.sha256 == checksum.sha256, stored.sizeBytes == checksum.sizeBytes else {
            throw SanctuaryError.uploadDamaged
        }
        localFiles.remove(file.url)
        return stored
    }

    public func download(_ file: RemoteFile) async throws -> URL {
        let access = try await accessTokens.access()
        let copy = try localFiles.newFile()
        do {
            try await remoteFiles.download(
                id: file.id, from: access.server, accessToken: access.accessToken, to: copy)
            let checksum = try await checksums.checksum(of: copy)
            guard checksum == FileChecksum(sizeBytes: file.sizeBytes, sha256: file.sha256) else {
                throw SanctuaryError.downloadDamaged
            }
            return try localFiles.rename(copy, to: file.name)
        } catch {
            localFiles.remove(copy)
            throw error
        }
    }

    public func discard(_ copy: URL) {
        localFiles.remove(copy)
    }
}
