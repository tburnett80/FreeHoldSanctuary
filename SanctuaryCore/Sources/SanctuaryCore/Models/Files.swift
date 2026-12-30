import Foundation

/// A file stored on the server.
public struct RemoteFile: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let contentType: String
    public let sizeBytes: Int64
    public let sha256: Data
    public let uploadedAt: Date
    public let takenAt: Date?
    /// Such as "2026-12", in the time where the photo was taken.
    public let takenMonth: String?
    /// Shared by files that make up one item.
    public let groupID: UUID?
    /// When the server erases the file for good. Nil unless it is in Recently deleted.
    public let eraseAt: Date?
    /// Nil from a server that cannot keep thumbnails.
    public var hasThumbnail: Bool?
    /// The folder it is in on the server, such as "2026/12" or "Family/Scans". Nil from a server that does not say.
    public let folder: String?

    public init(
        id: UUID, name: String, contentType: String, sizeBytes: Int64, sha256: Data, uploadedAt: Date,
        takenAt: Date? = nil, takenMonth: String? = nil, groupID: UUID? = nil, eraseAt: Date? = nil, hasThumbnail: Bool? = nil,
        folder: String? = nil
    ) {
        self.hasThumbnail = hasThumbnail
        self.folder = folder
        self.id = id
        self.name = name
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.uploadedAt = uploadedAt
        self.takenAt = takenAt
        self.takenMonth = takenMonth
        self.groupID = groupID
        self.eraseAt = eraseAt
    }

    public var isVideo: Bool { contentType.hasPrefix("video/") }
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
    public var url: URL
    public let name: String
    public let contentType: String
    public var takenAt: Date?
    public var groupID: UUID?
    /// Not to be sent over mobile data or a personal hotspot.
    public var unmeteredOnly: Bool
    /// The folder the user chose for it. Nil files it by when it was taken.
    public var folder: String?
    /// The item in Photos it was taken from, when that is known.
    public var libraryID: String?
    /// What its checksum is remembered under, so it counts as being on this device without being read again.
    public var originalKey: String?

    public init(
        id: UUID = UUID(), url: URL, name: String, contentType: String, takenAt: Date? = nil, groupID: UUID? = nil,
        unmeteredOnly: Bool = false, folder: String? = nil, libraryID: String? = nil,
        originalKey: String? = nil
    ) {
        self.originalKey = originalKey
        self.folder = folder
        self.libraryID = libraryID
        self.id = id
        self.url = url
        self.name = name
        self.contentType = contentType
        self.takenAt = takenAt
        self.groupID = groupID
        self.unmeteredOnly = unmeteredOnly
    }
}

extension FileToUpload {
    /// The same content to be sent under another ID.
    func withID(_ id: UUID) -> FileToUpload {
        FileToUpload(
            id: id, url: url, name: name, contentType: contentType, takenAt: takenAt, groupID: groupID,
            unmeteredOnly: unmeteredOnly, folder: folder, libraryID: libraryID,
            originalKey: originalKey)
    }
}

public struct FileChecksum: Codable, Hashable, Sendable {
    public let sizeBytes: Int64
    public let sha256: Data

    public init(sizeBytes: Int64, sha256: Data) {
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}
