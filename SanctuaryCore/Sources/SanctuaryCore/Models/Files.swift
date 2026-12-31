import Foundation

/// A file stored on the server.
public struct RemoteFile: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var contentType: String
    public let sizeBytes: Int64
    public let sha256: Data
    public let uploadedAt: Date
    public var takenAt: Date?
    /// Such as "2026-12", in the time where the photo was taken.
    public var takenMonth: String?
    /// `takenAt` as it was written, with the offset of the place, which sealing the details again must keep.
    public var takenAtText: String?
    /// Shared by files that make up one item.
    public let groupID: UUID?
    /// When the server erases the file for good. Nil unless it is in Recently deleted.
    public let eraseAt: Date?
    /// When it was moved to Recently deleted, as the list of changes says. Nil otherwise.
    public var deletedAt: Date?
    /// Nil from a server that cannot keep thumbnails.
    public var hasThumbnail: Bool?
    /// The folder it is in on the server, such as "2026/12" or "Family/Scans". Nil from a server that does not say.
    public var folder: String?
    /// Set on encrypted files: what the app recognises their original by.
    public var contentTag: Data?

    /// The public key it is encrypted for, and its encrypted details. Nil unless it is encrypted.
    public var key: String?
    public var info: Data?
    /// Of the original, from the details.
    public var original: FileChecksum?
    /// The file this one is the edited version of.
    public var editOf: UUID?
    /// Encrypted, and its details cannot be read with the key on this device.
    public var isUnreadable = false

    public init(
        id: UUID, name: String, contentType: String, sizeBytes: Int64, sha256: Data, uploadedAt: Date,
        takenAt: Date? = nil, takenMonth: String? = nil, groupID: UUID? = nil, eraseAt: Date? = nil, hasThumbnail: Bool? = nil,
        folder: String? = nil, contentTag: Data? = nil
    ) {
        self.contentTag = contentTag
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
    /// Whether Photos can take it. An unreadable file does not say, and is left to fail where it is used.
    public var isMedia: Bool {
        // Some camera formats have no type, so the name counts too.
        isUnreadable || isVideo || contentType.hasPrefix("image/")
            || Self.mediaExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static let mediaExtensions: Set = [
        "heic", "heif", "jpg", "jpeg", "png", "gif", "tif", "tiff", "webp", "bmp", "dng", "raw", "cr2", "cr3", "nef",
        "arw", "raf", "orf", "rw2", "mov", "mp4", "m4v", "avi", "3gp",
    ]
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
    public var name: String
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
    /// The file on the server this is the edited version of.
    public var editOf: UUID?
    /// Set once the file is encrypted, with the public key it is for and its encrypted details.
    public var contentTag: Data?
    public var key: String?
    public var info: Data?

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
        var other = FileToUpload(
            id: id, url: url, name: name, contentType: contentType, takenAt: takenAt, groupID: groupID,
            unmeteredOnly: unmeteredOnly, folder: folder, libraryID: libraryID,
            originalKey: originalKey)
        other.contentTag = contentTag
        other.key = key
        other.info = info
        other.editOf = editOf
        return other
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
