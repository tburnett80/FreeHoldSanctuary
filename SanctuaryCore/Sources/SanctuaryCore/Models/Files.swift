import Foundation

/// A file stored on the server.
public struct RemoteFile: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let contentType: String
    public let sizeBytes: Int64
    public let sha256: Data
    public let uploadedAt: Date

    public init(id: UUID, name: String, contentType: String, sizeBytes: Int64, sha256: Data, uploadedAt: Date) {
        self.id = id
        self.name = name
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.uploadedAt = uploadedAt
    }
}

public struct RemoteFilePage: Equatable, Sendable {
    public let files: [RemoteFile]
    /// Asks for the next page. Nil on the last one.
    public let next: UUID?

    public init(files: [RemoteFile], next: UUID?) {
        self.files = files
        self.next = next
    }
}

/// A local copy that is waiting to be uploaded. Its id stays the same when an upload is tried again, so the server
/// never stores it twice.
public struct FileToUpload: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let name: String
    public let contentType: String

    public init(id: UUID = UUID(), url: URL, name: String, contentType: String) {
        self.id = id
        self.url = url
        self.name = name
        self.contentType = contentType
    }
}

public struct FileChecksum: Equatable, Sendable {
    public let sizeBytes: Int64
    public let sha256: Data

    public init(sizeBytes: Int64, sha256: Data) {
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}
