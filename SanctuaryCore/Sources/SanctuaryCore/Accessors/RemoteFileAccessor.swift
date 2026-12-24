import Foundation

/// The files a user has on a FreeHold server.
public protocol RemoteFileAccessor: Sendable {
    /// Safe to repeat with the same file. `progress` gets the fraction sent so far.
    func upload(
        _ file: FileToUpload, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile
    func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage
    func download(id: UUID, from server: URL, accessToken: String, to destination: URL) async throws
}
