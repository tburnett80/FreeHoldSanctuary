import Foundation

/// Sends a file, continuing where an earlier try stopped when the server still has that part.
public protocol UploadEngine: Sendable {
    /// `resuming` says that the file's ID may have been used before, so the server is asked what it has.
    /// `progress` gets the fraction of the whole file the server has.
    func upload(
        _ file: FileToUpload, checksum: FileChecksum, to access: Access, resuming: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile
}

public struct DefaultUploadEngine: UploadEngine {
    private let remoteFiles: any RemoteFileAccessor
    private let localFiles: any LocalFileAccessor

    public init(remoteFiles: any RemoteFileAccessor, localFiles: any LocalFileAccessor) {
        self.remoteFiles = remoteFiles
        self.localFiles = localFiles
    }

    public func upload(
        _ file: FileToUpload, checksum: FileChecksum, to access: Access, resuming: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        let offset = resuming
            ? try await remoteFiles.uploadOffset(of: file.id, on: access.server, accessToken: access.accessToken)
            : 0
        do {
            return try await send(file, from: offset, checksum, access, progress)
        } catch SanctuaryError.uploadOffsetMismatch(let held) {
            // The server took in more, or gave some up, since it was asked. It says what it has now.
            return try await send(file, from: held, checksum, access, progress)
        }
    }

    private func send(
        _ file: FileToUpload, from offset: Int64, _ checksum: FileChecksum, _ access: Access,
        _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        let size = checksum.sizeBytes
        if offset > 0, offset <= size, let rest = rest(of: file.url, from: offset) {
            defer { localFiles.remove(rest) }
            var part = file
            part.url = rest
            return try await remoteFiles.upload(
                part, from: offset, checksum: checksum, to: access.server, accessToken: access.accessToken
            ) { sent in
                progress((Double(offset) + sent * Double(size - offset)) / Double(size))
            }
        }
        return try await remoteFiles.upload(
            file, from: 0, checksum: checksum, to: access.server, accessToken: access.accessToken,
            progress: progress)
    }

    /// Nil when there is no room for it. The whole file can still be sent, which needs none.
    private func rest(of url: URL, from offset: Int64) -> URL? {
        guard let copy = try? localFiles.newFile() else { return nil }
        do {
            try localFiles.copy(url, from: offset, to: copy)
            return copy
        } catch {
            localFiles.remove(copy)
            return nil
        }
    }
}
