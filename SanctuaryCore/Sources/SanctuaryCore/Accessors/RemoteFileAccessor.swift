import Foundation

/// The files a user has on a FreeHold server.
public protocol RemoteFileAccessor: Sendable {
    /// Safe to repeat with the same file. `progress` gets the fraction sent so far.
    ///
    /// To continue an upload, `offset` says how much the server has and `file.url` holds only what comes after it.
    /// `checksum` is always that of the whole file.
    func upload(
        _ file: FileToUpload, from offset: Int64, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile
    /// How much of an upload the server has. Zero when there is nothing, or when it cannot continue uploads.
    func uploadOffset(of id: UUID, on server: URL, accessToken: String) async throws -> Int64
    func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage
    /// What changed after a change number, deleted files included. No list and zero ask for everything.
    func changes(list: String?, after: Int64, on server: URL, accessToken: String) async throws -> FileChanges
    /// The folders that hold files. Nil from a server without folders.
    func folders(on server: URL, accessToken: String) async throws -> [String]?
    /// The folders kept by themselves, empty ones included. None from a server without them.
    func storedFolders(on server: URL, accessToken: String) async throws -> [StoredFolder]
    /// Creates a stored folder, or renames or moves the one with this id. An encrypted account sends `sealed`, the
    /// encrypted path and its key, in place of `path`.
    func saveFolder(id: UUID, path: String?, sealed: SealedRecord?, on server: URL, accessToken: String) async throws
    /// Gives a stored file another name or folder. Only what is not nil changes. An encrypted file takes `sealed`, all
    /// its details encrypted anew, in place of both.
    func setDetails(
        of id: UUID, name: String?, folder: String?, sealed: SealedRecord?, on server: URL, accessToken: String
    ) async throws
    /// Removes a stored folder, never a file. Does nothing when it is not there.
    func deleteFolder(id: UUID, on server: URL, accessToken: String) async throws
    /// Keeps a small picture of a stored file, replacing any there is.
    func uploadThumbnail(
        _ picture: SealedRecord, sha256: Data, of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws
    /// Nil when the server has none.
    func thumbnail(of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool) async throws
        -> SealedRecord?
    /// Removes a file's picture and leaves the file.
    func deleteThumbnail(of id: UUID, on server: URL, accessToken: String) async throws
    func download(
        id: UUID, from server: URL, accessToken: String, to destination: URL, unmeteredOnly: Bool
    ) async throws
    /// Moves a file to Recently deleted. Does nothing when it is not there.
    func delete(id: UUID, from server: URL, accessToken: String) async throws
    /// Lists Recently deleted, page by page like `list`.
    func listDeleted(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage
    /// Takes a file out of Recently deleted. Fails when it has been erased.
    func restore(id: UUID, on server: URL, accessToken: String) async throws
    /// Erases a file in Recently deleted for good. Does nothing when it is not there.
    func erase(id: UUID, from server: URL, accessToken: String) async throws
    /// Erases everything in Recently deleted.
    func emptyDeleted(on server: URL, accessToken: String) async throws
}
